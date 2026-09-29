defmodule Atelier.Patterns.Router do
  @moduledoc """
  One agent decides, and the run takes one road.

  A classifier reads the request, writes a decision, and each branch declares
  which decisions it answers. A ticket that is a refund goes to the refund agent
  and never near the escalation one, and the trace says which road it took and
  which it did not.

  This is the pattern conditional edges exist for, and the reason the engine
  learned to *skip*: a branch nobody took is settled rather than waited on, so a
  router's run completes with the roads not taken recorded as skipped instead of
  pending forever.

  ## Authored form

  A decision node and its branches:

      %{
        "decide" => %{
          "agent_key" => "support:classify",
          "label" => "Classify",
          "writes" => "route"
        },
        "branches" => [
          %{"when" => %{"equals" => "refund"}, "agent_key" => "support:refund",
            "label" => "Refund"},
          %{"when" => %{"equals" => "bug"}, "agent_key" => "support:bug", "label" => "Bug"},
          %{"otherwise" => true, "agent_key" => "support:general", "label" => "Anything else"}
        ]
      }

  `normalise/1` turns that into one node with an edge to each branch, every edge
  carrying the branch's condition against the decision's write key. A branch says
  what it answers; it never says what it is connected to, because there is only
  one thing it could be connected to.

  ## What it refuses

    * a router routes, so it needs a decision node and at least two branches —
      one branch is a chain with extra words;
    * the decision node writes exactly one key, because that key is what every
      branch is matched against;
    * a branch reads the decision's key or nothing, never another branch's
      output: two roads that are supposed to be alternatives are not alternatives
      if one reads the other;
    * at most one `otherwise`, since two defaults is a question with two answers.

  ## What it does not decide

  Whether the decision is any good. A classifier that answers `"refnd"` takes the
  `otherwise` branch, which is the correct behaviour and a prompt problem — and
  visible, because the trace says which branch ran.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Patterns.Pattern

  alias Atelier.Compositions.Condition
  alias Atelier.Compositions.Topology
  alias Atelier.Patterns.Graph

  @decision_key "route"

  @impl true
  def name, do: "router"

  @impl true
  def description, do: "One agent decides; the run takes one branch and skips the rest."

  @impl true
  def events, do: [:routed]

  @impl true
  def normalise(%{"decide" => decide, "branches" => branches})
      when is_map(decide) and is_list(branches) and branches != [] do
    decide = stringify(decide)
    key = decide["writes"] || @decision_key

    decision =
      decide
      |> Map.put_new("id", Topology.node_id())
      |> Map.put_new("label", decide["agent_key"] || "Decide")
      |> Map.put("reads", decide["reads"] || ["messages"])
      |> Map.put("writes", [key])

    nodes =
      Enum.with_index(branches, 1)
      |> Enum.map(fn {branch, index} ->
        branch = stringify(branch)

        branch
        |> Map.drop(~w(when otherwise))
        |> Map.put_new("id", Topology.node_id())
        |> Map.put_new("label", branch["agent_key"] || "Branch #{index}")
        |> Map.put("reads", branch["reads"] || [key])
        |> Map.put("writes", branch["writes"] || ["branch_#{index}"])
      end)

    edges =
      branches
      |> Enum.zip(nodes)
      |> Enum.map(fn {branch, node} ->
        %{"from" => decision["id"], "to" => node["id"], "when" => condition(branch, key)}
      end)

    {:ok, %{"nodes" => [decision | nodes], "edges" => edges}}
  end

  def normalise(%{"nodes" => _nodes} = topology), do: Graph.normalise(topology)

  def normalise(_authored),
    do: {:error, "a router is authored as a decision node and its branches"}

  @impl true
  def validate(topology) do
    case Topology.nodes(topology) do
      [] -> :ok
      nodes -> {:error, problems(topology, nodes)} |> ok_if_empty()
    end
  end

  @impl true
  def authored(topology), do: topology

  @impl true
  def edit(topology, operation, params), do: Graph.apply_edit(topology, operation, params)

  @impl true
  def settings, do: Graph.settings()

  @impl true
  def diff(before, now), do: Graph.diff(before, now)

  @doc """
  The node that decides, or nil.

  The node with more than one edge out, or — for a router somebody is part way
  through writing — the one whose out-edges carry conditions. Recognising a
  half-written router is what lets the editor say "this needs another branch"
  instead of "this is not a router at all".
  """
  @spec decision(map()) :: map() | nil
  def decision(topology) do
    Enum.find(Topology.nodes(topology), &branching?(topology, &1)) ||
      Enum.find(Topology.nodes(topology), &conditional?(topology, &1))
  end

  defp branching?(topology, node),
    do: length(Topology.edges_out_of(topology, node["id"])) > 1

  defp conditional?(topology, node) do
    topology
    |> Topology.edges_out_of(node["id"])
    |> Enum.any?(&(&1["when"] != nil))
  end

  @doc "Each branch, as `{node, condition}`, in the order the edges were written."
  @spec branches(map()) :: [{map(), term()}]
  def branches(topology) do
    case decision(topology) do
      nil ->
        []

      node ->
        for edge <- Topology.edges_out_of(topology, node["id"]),
            branch = Topology.node(topology, edge["to"]),
            branch != nil,
            do: {branch, edge["when"]}
    end
  end

  ## Internal -----------------------------------------------------------------

  defp problems(topology, _nodes) do
    decision = decision(topology)

    cond do
      is_nil(decision) ->
        ["a router needs one node with branches out of it; this has none"]

      length(Topology.successors(topology, decision["id"])) < 2 ->
        ["a router needs at least two branches; one branch is a chain"]

      true ->
        decision_problems(decision) ++
          default_problems(topology, decision) ++ branch_problems(topology, decision)
    end
  end

  defp decision_problems(decision) do
    case List.wrap(decision["writes"]) do
      [_one] ->
        []

      writes ->
        [
          "#{label(decision)} writes #{length(writes)} keys; a router's decision writes " <>
            "exactly one, because that is what every branch is matched against"
        ]
    end
  end

  defp default_problems(topology, decision) do
    defaults =
      topology
      |> Topology.edges_out_of(decision["id"])
      |> Enum.count(&match?(%{"otherwise" => true}, &1["when"]))

    if defaults > 1,
      do: ["a router has at most one default branch; this has #{defaults}"],
      else: []
  end

  # Two roads that are supposed to be alternatives are not alternatives if one
  # reads the other. This is the rule the universal ones cannot express: they
  # check that a read is fed, and a branch reading a sibling *is* fed — by a node
  # that will not have run.
  defp branch_problems(topology, decision) do
    key = decision["writes"] |> List.wrap() |> List.first()
    branch_ids = MapSet.new(Topology.successors(topology, decision["id"]))

    writes =
      for node <- Topology.nodes(topology),
          MapSet.member?(branch_ids, node["id"]),
          write <- List.wrap(node["writes"]),
          into: %{},
          do: {write, node}

    for node <- Topology.nodes(topology),
        MapSet.member?(branch_ids, node["id"]),
        read <- Topology.read_keys(node),
        read != key,
        sibling = writes[read],
        sibling != nil and sibling["id"] != node["id"],
        do:
          "#{label(node)} reads #{inspect(read)}, which #{label(sibling)} writes — " <>
            "they are alternative branches, so only one of them will have run"
  end

  defp condition(branch, key) do
    cond do
      branch["otherwise"] == true or branch[:otherwise] == true ->
        %{"otherwise" => true}

      is_map(branch["when"]) ->
        branch["when"] |> stringify() |> Map.put_new("key", key)

      is_binary(branch["when"]) ->
        %{"key" => key, "equals" => branch["when"]}

      true ->
        %{"otherwise" => true}
    end
  end

  defp ok_if_empty({:error, []}), do: :ok
  defp ok_if_empty(other), do: other

  defp label(node), do: node["label"] || node["id"]

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(other), do: other

  @doc false
  # Kept so a screen can name the vocabulary without reaching past the pattern.
  def condition_forms, do: Condition.forms()
end

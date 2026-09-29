defmodule Atelier.Compositions.Topology do
  @moduledoc """
  The nodes of a composition and the edges between them.

  This is what a chain's ordered step list became once a chain stopped being
  the only shape. A chain is a topology whose edges form a line; a router is
  one node with conditional edges out; a parallel-and-judge fans out and joins.
  The engine sees nodes and edges and nothing else, which is why one engine can
  run every pattern.

  ## A node

      %{
        "id" => "n_4f2a91",          # generated once, never changes
        "label" => "Terraform Generator",
        "agent_key" => "infra:terraform",
        "agent_version" => 7,        # or nil, meaning follow live
        "reads" => ["plan"],         # keys taken from the run's shared state
        "writes" => ["terraform"],   # keys merged back into it
        "gate" => "approval",        # optional
        "verify" => "terraform",     # optional
        "repair" => %{"max" => 3}    # optional
      }

  **The id is the identity and the label is not.** Everything that refers to a
  node later — a run row, a trace, a path assertion, a diff — refers to the id,
  so relabelling a node keeps its history and every assertion written against
  it. The label is what a person reads and may change freely.

  ## An edge

      %{"from" => "n_4f2a91", "to" => "n_88b3c2", "when" => nil}

  `when` is an `Atelier.Compositions.Condition`; `nil` means always. An edge that
  is not taken is not a node left waiting — the engine marks what it leads to as
  **skipped**, and a skipped node's own successors inherit that, so a branch
  nobody took settles the whole branch rather than stalling the run.

  ## What is checked, and when

  A topology is validated when a version is created, not when a run reaches a
  bad node. Three rules, all decidable from the topology alone:

    * every edge names nodes that exist;
    * no two nodes that can be ready at the same time declare the same write
      key — they would race, and which won would depend on scheduling;
    * every node's `reads` are written by something upstream, or supplied as
      the run's input;
    * every edge's condition is one `Atelier.Compositions.Condition` can
      evaluate.

  "Can be ready at the same time" means neither node reaches the other through
  the edges. Nodes in a line may reuse a write key freely, because they never
  run together.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Compositions.Condition

  @doc "A new node id. Short enough to read in a trace, long enough not to collide."
  @spec node_id() :: String.t()
  def node_id, do: "n_" <> (8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower))

  @doc "The nodes, as stored."
  @spec nodes(map()) :: [map()]
  def nodes(%{"nodes" => nodes}) when is_list(nodes), do: nodes
  def nodes(_topology), do: []

  @doc "The edges, as stored."
  @spec edges(map()) :: [map()]
  def edges(%{"edges" => edges}) when is_list(edges), do: edges
  def edges(_topology), do: []

  @doc "The node with `id`, or nil."
  @spec node(map(), String.t()) :: map() | nil
  def node(topology, id), do: Enum.find(nodes(topology), &(&1["id"] == id))

  @doc "The ids of the nodes with an edge into `id`."
  @spec predecessors(map(), String.t()) :: [String.t()]
  def predecessors(topology, id),
    do: for(e <- edges(topology), e["to"] == id, do: e["from"])

  @doc "The edges into `id`."
  @spec edges_into(map(), String.t()) :: [map()]
  def edges_into(topology, id), do: Enum.filter(edges(topology), &(&1["to"] == id))

  @doc "The edges out of `id`."
  @spec edges_out_of(map(), String.t()) :: [map()]
  def edges_out_of(topology, id), do: Enum.filter(edges(topology), &(&1["from"] == id))

  @doc "The ids of the nodes `id` has an edge to."
  @spec successors(map(), String.t()) :: [String.t()]
  def successors(topology, id),
    do: for(e <- edges(topology), e["from"] == id, do: e["to"])

  @doc "The nodes with no edges in: where a run starts."
  @spec entry_nodes(map()) :: [map()]
  def entry_nodes(topology),
    do: Enum.filter(nodes(topology), &(predecessors(topology, &1["id"]) == []))

  @doc """
  Whether `from` reaches `to` by following edges.

  Cycle-safe: a reflection loop is a cyclic topology, and the naive recursion
  this replaces would not terminate on one. Every id is visited at most once.
  """
  @spec reaches?(map(), String.t(), String.t()) :: boolean()
  def reaches?(topology, from, to), do: reaches?(topology, [from], to, MapSet.new())

  defp reaches?(_topology, [], _to, _seen), do: false

  defp reaches?(topology, [id | rest], to, seen) do
    cond do
      MapSet.member?(seen, id) ->
        reaches?(topology, rest, to, seen)

      true ->
        next = successors(topology, id)

        if to in next,
          do: true,
          else: reaches?(topology, rest ++ next, to, MapSet.put(seen, id))
    end
  end

  @doc """
  Whether two nodes can ever be ready at the same time: neither reaches the
  other. This is what makes a write conflict decidable before a run starts.
  """
  @spec concurrent?(map(), String.t(), String.t()) :: boolean()
  def concurrent?(topology, a, b),
    do: not reaches?(topology, a, b) and not reaches?(topology, b, a)

  @doc """
  Every problem with `topology`, as sentences. An empty list means it is legal.
  """
  @spec problems(map(), [String.t()]) :: [String.t()]
  def problems(topology, supplied \\ []) do
    node_ids(topology) ++
      dangling_edges(topology) ++
      edge_conditions(topology) ++
      write_conflicts(topology) ++ unfed_reads(topology, supplied)
  end

  # A condition nobody can evaluate is a branch that silently never runs, and
  # the run it never runs in reports completed. Caught when the version is
  # created, like every other rule here.
  defp edge_conditions(topology) do
    for edge <- edges(topology),
        not Condition.valid?(edge["when"]),
        do:
          "the edge from #{inspect(edge["from"])} to #{inspect(edge["to"])} has a " <>
            "condition this build cannot evaluate: #{inspect(edge["when"])}"
  end

  # An id is what a run row, a trace, a claim and an assertion all refer to.
  # Two nodes sharing one, or a node with none, makes every one of those
  # ambiguous — and the claim index would refuse the second node to run.
  defp node_ids(topology) do
    ids = Enum.map(nodes(topology), & &1["id"])

    missing =
      for node <- nodes(topology),
          not is_binary(node["id"]),
          do: "#{label(node)} has no node id"

    duplicated =
      ids
      |> Enum.filter(&is_binary/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_id, count} -> count > 1 end)
      |> Enum.map(fn {id, count} -> "#{count} nodes share the id #{inspect(id)}" end)

    missing ++ duplicated
  end

  defp dangling_edges(topology) do
    ids = MapSet.new(nodes(topology), & &1["id"])

    for e <- edges(topology),
        missing <- [e["from"], e["to"]],
        not MapSet.member?(ids, missing),
        uniq: true,
        do: "an edge names #{inspect(missing)}, which is not a node here"
  end

  defp write_conflicts(topology) do
    for a <- nodes(topology),
        b <- nodes(topology),
        a["id"] < b["id"],
        concurrent?(topology, a["id"], b["id"]),
        key <- List.wrap(a["writes"]),
        key in List.wrap(b["writes"]),
        do:
          "#{label(a)} and #{label(b)} can run at the same time and both write " <>
            "#{inspect(key)}; one would overwrite the other"
  end

  defp unfed_reads(topology, supplied) do
    supplied = MapSet.new(supplied)

    for node <- nodes(topology),
        key <- read_keys(node),
        not MapSet.member?(supplied, key),
        not written_upstream?(topology, node["id"], key),
        do: "#{label(node)} reads #{inspect(key)}, which nothing before it writes"
  end

  @doc """
  The specific keys a node reads, or none when it reads whatever there is.

  `"accumulate"` and a missing `reads` both mean the whole state, which is
  always fed by definition — there is no key to go looking for.
  """
  @spec read_keys(map()) :: [String.t()]
  def read_keys(%{"reads" => keys}) when is_list(keys), do: keys
  def read_keys(_node), do: []

  defp written_upstream?(topology, id, key) do
    Enum.any?(nodes(topology), fn other ->
      other["id"] != id and key in List.wrap(other["writes"]) and
        reaches?(topology, other["id"], id)
    end)
  end

  defp label(node), do: node["label"] || node["id"]
end

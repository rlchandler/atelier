defmodule Atelier.Patterns.Graph do
  @moduledoc """
  Nodes and edges, written out.

  The engine's own form, with nothing added and nothing assumed. Every other
  pattern is a shape this could express and a set of rules about which shapes are
  allowed; this is the one that allows all of them, for an arrangement nobody has
  a pattern for yet.

  That makes it the escape hatch, and the thing to reach for last. A router
  written as a graph runs exactly the same and tells a reviewer nothing about
  what it is; written as a router, the shape is named and the rules are checked.

  ## Authored form

  A map of nodes and edges, which is also what is stored — `normalise/1` fills in
  the ids and the empty lists and changes nothing else:

      %{
        "nodes" => [
          %{"id" => "n1", "label" => "Read", "agent_key" => "support:read",
            "reads" => ["ticket"], "writes" => ["summary"]},
          %{"id" => "n2", "label" => "Answer", "agent_key" => "support:answer",
            "reads" => ["summary"], "writes" => ["reply"]}
        ],
        "edges" => [%{"from" => "n1", "to" => "n2"}]
      }

  A node declares its own `reads` and `writes` here, unlike a chain where the
  position implies them. That is the trade: the shape is unconstrained, so
  nothing can be inferred.

  ## What it refuses

  Only what the topology refuses anyway — dangling edges, duplicate ids, write
  races, unfed reads, conditions nobody can evaluate — plus two of its own:

    * a graph needs somewhere to start, so at least one node with no edges in;
    * a node connected to nothing is a node somebody added and forgot to wire;
    * a node with edges in that nothing the run starts from reaches never runs,
      and no error would say so.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Patterns.Pattern

  alias Atelier.Compositions.Topology

  @impl true
  def name, do: "graph"

  @impl true
  def description, do: "Nodes and edges, written out. Any shape the engine can run."

  @impl true
  def events, do: []

  @impl true
  def normalise(%{} = authored) do
    nodes =
      authored
      |> Topology.nodes()
      |> Enum.map(fn node ->
        node
        |> stringify()
        |> Map.put_new("id", Topology.node_id())
        |> Map.put_new("reads", [])
        |> Map.put_new("writes", [])
        |> label()
      end)

    {:ok, %{"nodes" => nodes, "edges" => Enum.map(Topology.edges(authored), &stringify/1)}}
  end

  def normalise(_authored),
    do: {:error, "a graph is authored as a map of nodes and edges"}

  @impl true
  def validate(topology) do
    case entry_problems(topology) ++ unreachable(topology) do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  @impl true
  def authored(topology), do: topology

  @impl true
  def edit(topology, operation, params), do: apply_edit(topology, operation, params)

  @impl true
  def settings do
    [
      %{key: "pin", label: "Agent version", type: :text, hint: "A version number, or \"live\""},
      %{key: "reads", label: "Reads", type: :text, hint: "State keys, comma separated"},
      %{key: "writes", label: "Writes", type: :text, hint: "State keys, comma separated"},
      %{
        key: "gate",
        label: "Gate",
        type: :select,
        options: [{"", "None"}, {"approval", "Wait for an approval"}]
      },
      %{key: "verify", label: "Verify", type: :text, hint: "A check the host implements"},
      %{key: "repair_max", label: "Repair attempts", type: :number},
      %{key: "context", label: "Context variables", type: :text, hint: "Comma separated"}
    ]
  end

  @impl true
  def diff(before, now) do
    was = MapSet.new(Topology.nodes(before), & &1["id"])
    is = MapSet.new(Topology.nodes(now), & &1["id"])
    labels = Map.new(Topology.nodes(before) ++ Topology.nodes(now), &{&1["id"], label_of(&1)})

    node_changes(was, is, labels) ++ edge_changes(before, now, labels)
  end

  ## Editing ------------------------------------------------------------------

  @doc false
  # Shared with the patterns built on this one, which edit the same nodes and
  # edges and differ only in which arrangements they allow.
  def apply_edit(topology, :add, %{"agent_key" => key} = params) do
    node =
      %{
        "id" => Topology.node_id(),
        "agent_key" => key,
        "label" => present(params["label"]) || key,
        "reads" => [],
        "writes" => [],
        "agent_version" => nil,
        "follow_live" => false
      }

    Map.put(topology, "nodes", Topology.nodes(topology) ++ [node])
  end

  def apply_edit(topology, :remove, %{"position" => position}) do
    case Enum.at(Topology.nodes(topology), position - 1) do
      nil ->
        topology

      node ->
        id = node["id"]

        %{
          "nodes" => List.delete_at(Topology.nodes(topology), position - 1),
          "edges" => Enum.reject(Topology.edges(topology), &(&1["from"] == id or &1["to"] == id))
        }
    end
  end

  # An arrangement that is not a line has no "up": the order nodes are written in
  # is presentation, and moving one changes nothing about what runs.
  def apply_edit(topology, :move, %{"position" => position, "direction" => direction}) do
    nodes = Topology.nodes(topology)
    index = position - 1
    target = if direction == :up, do: index - 1, else: index + 1

    if index in 0..(length(nodes) - 1)//1 and target in 0..(length(nodes) - 1)//1 do
      Map.put(topology, "nodes", swap(nodes, index, target))
    else
      topology
    end
  end

  def apply_edit(topology, :settings, %{"position" => position} = params) do
    Map.put(
      topology,
      "nodes",
      List.update_at(Topology.nodes(topology), position - 1, &apply_settings(&1, params))
    )
  end

  def apply_edit(topology, :connect, %{"from" => from, "to" => to} = params) do
    edge =
      %{"from" => from, "to" => to}
      |> put_present("when", condition(params))

    Map.put(topology, "edges", Enum.uniq(Topology.edges(topology) ++ [edge]))
  end

  def apply_edit(topology, :disconnect, %{"from" => from, "to" => to}) do
    Map.put(
      topology,
      "edges",
      Enum.reject(Topology.edges(topology), &(&1["from"] == from and &1["to"] == to))
    )
  end

  def apply_edit(topology, _operation, _params), do: topology

  @doc false
  # A condition from what a form sends: a key, a form, and a value. Nothing at
  # all means an edge that is always taken, which is what most edges are.
  def condition(%{"condition" => "otherwise"}), do: %{"otherwise" => true}

  def condition(%{"condition" => form, "condition_key" => key} = params)
      when form in ~w(equals in matches present) and is_binary(key) and key != "" do
    value = params["condition_value"]

    case form do
      "equals" -> %{"key" => key, "equals" => to_string(value)}
      "in" -> %{"key" => key, "in" => split(value)}
      "matches" -> %{"key" => key, "matches" => to_string(value)}
      "present" -> %{"key" => key, "present" => value not in ["false", false]}
    end
  end

  def condition(_params), do: nil

  @doc false
  def apply_settings(node, params) do
    node
    |> Map.drop(~w(gate verify repair context))
    |> Map.put("label", present(params["label"]) || node["label"])
    |> put_pin(params["pin"])
    |> put_keys("reads", params["reads"])
    |> put_keys("writes", params["writes"])
    |> put_present("gate", present(params["gate"]))
    |> put_present("verify", present(params["verify"]))
    |> put_repair(params["repair_max"])
    |> put_list("context", params["context"])
  end

  ## Internal -----------------------------------------------------------------

  defp entry_problems(topology) do
    case {Topology.nodes(topology), Topology.entry_nodes(topology)} do
      {[], _entries} -> []
      {_nodes, []} -> ["a graph needs somewhere to start; every node has an edge into it"]
      {_nodes, _entries} -> []
    end
  end

  # Two ways a node is not part of the graph, and they need saying differently.
  #
  # An **isolated** node has no edges at all. It is an entry node by the letter
  # of the rule — nothing points at it — and it is almost always a node somebody
  # added and forgot to connect, which is exactly the moment a check is worth
  # having.
  #
  # An **unreachable** node has edges in, but nothing the run starts from leads
  # to it: a subgraph fed only by its own cycle. It never runs, and no error
  # would say so.
  defp unreachable(topology) do
    case Topology.nodes(topology) do
      [_only] -> []
      nodes -> isolated(topology, nodes) ++ stranded(topology, nodes)
    end
  end

  defp isolated(topology, nodes) do
    for node <- nodes,
        id = node["id"],
        Topology.edges_into(topology, id) == [],
        Topology.edges_out_of(topology, id) == [],
        do: "#{label_of(node)} is connected to nothing; add an edge or remove it"
  end

  defp stranded(topology, nodes) do
    entries =
      for node <- nodes,
          Topology.edges_into(topology, node["id"]) == [],
          Topology.edges_out_of(topology, node["id"]) != [],
          do: node["id"]

    for node <- nodes,
        id = node["id"],
        id not in entries,
        Topology.edges_into(topology, id) != [],
        not Enum.any?(entries, &Topology.reaches?(topology, &1, id)),
        do: "#{label_of(node)} cannot be reached from anywhere the run starts"
  end

  defp node_changes(was, is, labels) do
    added = MapSet.difference(is, was) |> Enum.map(&"node added: #{labels[&1]}")
    removed = MapSet.difference(was, is) |> Enum.map(&"node removed: #{labels[&1]}")

    Enum.sort(added) ++ Enum.sort(removed)
  end

  defp edge_changes(before, now, labels) do
    was = MapSet.new(Topology.edges(before), &edge_key/1)
    is = MapSet.new(Topology.edges(now), &edge_key/1)

    added =
      MapSet.difference(is, was)
      |> Enum.map(fn {from, to, when_} -> "edge added: #{describe(from, to, when_, labels)}" end)

    removed =
      MapSet.difference(was, is)
      |> Enum.map(fn {from, to, when_} ->
        "edge removed: #{describe(from, to, when_, labels)}"
      end)

    Enum.sort(added) ++ Enum.sort(removed)
  end

  defp edge_key(edge), do: {edge["from"], edge["to"], edge["when"]}

  defp describe(from, to, nil, labels), do: "#{labels[from] || from} → #{labels[to] || to}"

  defp describe(from, to, condition, labels),
    do:
      "#{labels[from] || from} → #{labels[to] || to} " <>
        "(#{Atelier.Compositions.Condition.form(condition)})"

  defp label(node), do: Map.put_new(node, "label", node["agent_key"] || node["id"])

  defp label_of(node), do: node["label"] || node["id"]

  defp put_pin(node, "live"),
    do: node |> Map.put("agent_version", nil) |> Map.put("follow_live", true)

  defp put_pin(node, pin) when is_binary(pin) do
    case Integer.parse(pin) do
      {version, ""} -> node |> Map.put("agent_version", version) |> Map.delete("follow_live")
      _ -> node
    end
  end

  defp put_pin(node, _pin), do: node

  defp put_keys(node, key, value) do
    case split(value) do
      [] -> Map.put(node, key, [])
      keys -> Map.put(node, key, keys)
    end
  end

  defp put_list(node, key, value) do
    case split(value) do
      [] -> node
      values -> Map.put(node, key, values)
    end
  end

  defp put_repair(node, max) do
    case parse_int(max) do
      nil -> node
      0 -> node
      max -> Map.put(node, "repair", %{"max" => max})
    end
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp split(nil), do: []
  defp split(list) when is_list(list), do: list

  defp split(value) when is_binary(value),
    do: value |> String.split(~r/[,\s]+/, trim: true) |> Enum.map(&String.trim/1)

  defp split(_value), do: []

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} when int >= 0 -> int
      _ -> nil
    end
  end

  defp parse_int(_value), do: nil

  defp present(nil), do: nil

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(value), do: value

  defp swap(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)
    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(other), do: other
end

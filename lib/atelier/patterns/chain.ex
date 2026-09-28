defmodule Atelier.Patterns.Chain do
  @moduledoc """
  Agents in a line, each handed what the one before it produced.

  The first pattern, and the one every other is measured against — not because
  it is the most interesting shape but because it is the one that already
  worked. A chain's topology is a path: every node has at most one edge in and
  at most one out, and the ready set is never larger than one, which is why a
  hand-written loop over a chain reads exactly as it did before the engine
  existed.

  ## Authored form

  A list of steps, as a chain has always been written:

      [
        %{"label" => "Outline", "agent_key" => "writer:outline"},
        %{"label" => "Draft", "agent_key" => "writer:draft", "gate" => "approval"}
      ]

  `normalise/1` assigns each step a node id, gives it `reads` and `writes`
  derived from its position, and joins them with edges. The author never names
  a node id or an edge; a chain is a line and the line is implied by the order.
  """

  @behaviour Atelier.Patterns.Pattern

  alias Atelier.Compositions.Topology

  @impl true
  def name, do: "chain"

  @impl true
  def description, do: "Agents in a line, each handed what the one before produced."

  @impl true
  def events, do: []

  @impl true
  def normalise(steps) when is_list(steps) do
    nodes =
      steps
      |> Enum.with_index()
      |> Enum.map(fn {step, index} ->
        step = stringify(step)
        previous = if index == 0, do: [], else: [output_key(index - 1)]

        step
        |> Map.put_new("id", Topology.node_id())
        |> Map.put_new("label", step["name"] || step["agent_key"] || "Step #{index + 1}")
        |> Map.put_new("reads", previous)
        |> Map.put_new("writes", [output_key(index)])
      end)

    edges =
      nodes
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] -> %{"from" => a["id"], "to" => b["id"]} end)

    {:ok, %{"nodes" => nodes, "edges" => edges}}
  end

  def normalise(_other), do: {:error, "a chain is authored as a list of steps"}

  @impl true
  def validate(topology) do
    nodes = Topology.nodes(topology)

    problems =
      Enum.flat_map(nodes, fn node ->
        id = node["id"]
        ins = length(Topology.predecessors(topology, id))
        outs = length(Topology.successors(topology, id))

        cond do
          ins > 1 -> ["#{label(node)} has #{ins} steps before it; a chain is a line"]
          outs > 1 -> ["#{label(node)} has #{outs} steps after it; a chain is a line"]
          true -> []
        end
      end) ++ entry_problems(nodes, topology)

    if problems == [], do: :ok, else: {:error, problems}
  end

  @impl true
  def diff(before, now) do
    was = Enum.map(Topology.nodes(before), &label/1)
    is = Enum.map(Topology.nodes(now), &label/1)

    cond do
      was == is -> []
      length(was) != length(is) -> ["the steps went from #{length(was)} to #{length(is)}"]
      true -> ["the steps are now #{Enum.join(is, " → ")}, and were #{Enum.join(was, " → ")}"]
    end
  end

  # A line has exactly one beginning. Zero means a cycle, more than one means
  # this is not a line at all.
  defp entry_problems([], _topology), do: []

  defp entry_problems(_nodes, topology) do
    case Topology.entry_nodes(topology) do
      [_one] -> []
      [] -> ["a chain has no first step, so its steps form a loop"]
      many -> ["a chain has one first step; this has #{length(many)}"]
    end
  end

  defp output_key(index), do: "step_#{index + 1}"

  defp label(node), do: node["label"] || node["id"]

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end

defmodule Atelier.Patterns.ParallelJudge do
  @moduledoc """
  Several agents answer the same question, and one picks.

  A brief fans out to workers that run at once, and a judge reads all of them and
  decides. It is the shape you reach for when the answer is a matter of taste —
  three drafts and an editor — or when one model is unreliable and three of them
  disagreeing is the signal.

  This is the pattern the engine's concurrency exists for, and the one that makes
  the write-conflict rule earn its keep: three workers that all wrote `"draft"`
  would race, and which won would depend on scheduling.

  ## Authored form

  A brief, some workers, and a judge:

      %{
        "brief" => %{"agent_key" => "write:brief", "label" => "Brief"},
        "workers" => [
          %{"agent_key" => "write:formal", "label" => "Formal"},
          %{"agent_key" => "write:plain", "label" => "Plain"}
        ],
        "judge" => %{"agent_key" => "write:judge", "label" => "Judge"}
      }

  `normalise/1` gives each worker its own write key, points the brief at all of
  them and all of them at the judge, and gives the judge every worker's key to
  read. Nobody writes an edge.

  The brief is optional: without one the workers are entry nodes and read the
  run's own messages, which is the right shape when the question is the request
  itself.

  ## What it refuses

    * at least two workers — one worker and a judge is a chain with a ceremony;
    * exactly one judge, and every worker reaches it, because a worker nothing
      reads is work nobody asked for;
    * the judge reads every worker, because a judge that reads two of three is
      not judging the third.

  ## The gate belongs on the judge

  A worker is cheap and disposable; the judge's answer is the run's. A
  composition that gates a worker pauses two thirds of a fan-out waiting for
  somebody to approve a draft nobody will read, which is why the editor offers
  the gate where it does.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Patterns.Pattern

  alias Atelier.Compositions.Topology
  alias Atelier.Patterns.Graph

  @impl true
  def name, do: "parallel_judge"

  @impl true
  def description, do: "Several agents answer at once; one judge reads them all and picks."

  @impl true
  def events, do: [:judged]

  # The brief clause first: a map with a brief also matches the one without, and
  # Elixir takes the first that matches — so the other order silently dropped
  # every brief anybody wrote.
  @impl true
  def normalise(%{"brief" => brief, "workers" => workers, "judge" => judge})
      when is_map(brief) and is_list(workers) and is_map(judge) and workers != [] do
    do_normalise(brief, workers, judge)
  end

  def normalise(%{"workers" => workers, "judge" => judge})
      when is_list(workers) and is_map(judge) and workers != [] do
    do_normalise(nil, workers, judge)
  end

  def normalise(%{"nodes" => _nodes} = topology), do: Graph.normalise(topology)

  def normalise(_authored),
    do: {:error, "a parallel-and-judge is authored as workers and a judge, optionally a brief"}

  @impl true
  def validate(topology) do
    case Topology.nodes(topology) do
      [] -> :ok
      _nodes -> ok_if_empty({:error, problems(topology)})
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

  @doc "The node every worker feeds, or nil."
  @spec judge(map()) :: map() | nil
  def judge(topology) do
    Enum.find(Topology.nodes(topology), fn node ->
      length(Topology.predecessors(topology, node["id"])) > 1
    end)
  end

  @doc "The nodes that answer at once."
  @spec workers(map()) :: [map()]
  def workers(topology) do
    case judge(topology) do
      nil ->
        []

      node ->
        for id <- Topology.predecessors(topology, node["id"]), do: Topology.node(topology, id)
    end
  end

  ## Internal -----------------------------------------------------------------

  defp do_normalise(brief, workers, judge) do
    brief_node = brief && node_from(brief, "Brief", ["messages"], ["brief"])
    reads = if brief_node, do: ["brief"], else: ["messages"]

    worker_nodes =
      workers
      |> Enum.with_index(1)
      |> Enum.map(fn {worker, index} ->
        node_from(worker, "Worker #{index}", reads, ["answer_#{index}"])
      end)

    judge_node =
      node_from(judge, "Judge", Enum.flat_map(worker_nodes, & &1["writes"]), ["verdict"])

    nodes = Enum.reject([brief_node | worker_nodes] ++ [judge_node], &is_nil/1)

    fan_out =
      if brief_node,
        do: Enum.map(worker_nodes, &%{"from" => brief_node["id"], "to" => &1["id"]}),
        else: []

    join = Enum.map(worker_nodes, &%{"from" => &1["id"], "to" => judge_node["id"]})

    {:ok, %{"nodes" => nodes, "edges" => fan_out ++ join}}
  end

  defp node_from(attrs, default_label, reads, writes) do
    attrs = stringify(attrs)

    attrs
    |> Map.put_new("id", Topology.node_id())
    |> Map.put_new("label", attrs["agent_key"] || default_label)
    |> Map.put("reads", attrs["reads"] || reads)
    |> Map.put("writes", attrs["writes"] || writes)
  end

  defp problems(topology) do
    case judge(topology) do
      nil ->
        # Covers both ways of getting here: an arrangement with no join at all,
        # and one worker feeding a judge — which is a chain, and the message a
        # person needs is the same one.
        ["a parallel-and-judge needs at least two workers feeding one judge"]

      judge ->
        workers = workers(topology)

        worker_count(workers) ++
          judge_count(topology, judge) ++
          judge_reads(judge, workers) ++ dangling_workers(topology, judge)
    end
  end

  defp worker_count(workers) when length(workers) < 2,
    do: ["a parallel-and-judge needs at least two workers; one worker is a chain"]

  defp worker_count(_workers), do: []

  defp judge_count(topology, judge) do
    joins =
      Enum.filter(Topology.nodes(topology), fn node ->
        length(Topology.predecessors(topology, node["id"])) > 1
      end)

    case joins do
      [^judge] -> []
      several -> ["a parallel-and-judge has one judge; this has #{length(several)}"]
    end
  end

  # A judge that reads two of three workers is not judging the third, and the
  # universal rules cannot catch it: reading less than you are given is legal
  # everywhere else.
  defp judge_reads(judge, workers) do
    read = MapSet.new(Topology.read_keys(judge))

    for worker <- workers,
        write <- List.wrap(worker["writes"]),
        not MapSet.member?(read, write),
        do:
          "#{label(judge)} does not read #{inspect(write)}, which #{label(worker)} writes — " <>
            "a judge reads every worker or it is not judging them all"
  end

  # A node that is neither the judge, nor feeds it, nor feeds something that
  # does, is work nobody asked for.
  defp dangling_workers(topology, judge) do
    for node <- Topology.nodes(topology),
        node["id"] != judge["id"],
        not Topology.reaches?(topology, node["id"], judge["id"]),
        do: "#{label(node)} does not reach #{label(judge)}; nothing reads what it writes"
  end

  defp ok_if_empty({:error, []}), do: :ok
  defp ok_if_empty(other), do: other

  defp label(node), do: node["label"] || node["id"]

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(other), do: other
end

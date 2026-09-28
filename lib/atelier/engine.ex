defmodule Atelier.Engine do
  @moduledoc """
  Runs a composition: which nodes are ready, claiming one, running it, and
  merging what it produced.

  One engine for every pattern. A chain, a router, a supervisor and a
  parallel-and-judge differ in their topology and in which topologies their
  pattern allows — not in how a node is gated, retried, recorded or traced.
  Those are implemented once, here, which is the whole reason the pattern
  library is additive rather than a dozen runners each with its own bugs.

  ## Driving it

  Four levels of involvement, and all four are supported deliberately:

      # 1. Run it and read the result.
      {:ok, run} = Engine.run(composition, input)

      # 2. Drive the loop yourself, which is how you use your own job queue.
      {:ok, run} = Engine.start(composition, input)
      case Engine.ready(run) do
        []      -> :done
        [node]  -> Engine.advance(run, node)
        nodes   -> Enum.each(nodes, &enqueue/1)   # your queue, your concurrency
      end

      # 3. `Atelier.Engine.Driver`, where we write the loop and you make the
      #    decisions — approve, retry, park, give up.
      #
      # 4. `Atelier.Engine.Host`, orthogonal to all three: what you inject into
      #    each node — context, agent options, verifications, side effects.

  ## Claiming

  A node's run row *is* its claim, taken by inserting it against a unique index
  on `(parent_run_id, node_id, iteration)`. Two drivers, or two tasks in one
  fan-out, race to insert and exactly one wins; the loser reads the constraint
  violation and knows the node is taken. Atomic without a lock, and the
  evidence stays: the run that claimed the node is the run that happened.

  This is not defensive. `run/3` executes a ready set concurrently, so two
  tasks reaching one node is the ordinary case rather than a rare race.

  ## Concurrency

  A fan-out runs at once, capped by `:max_concurrency`. The nodes run in
  spawned tasks; the **merge happens in one process**, because two nodes
  writing disjoint keys would still race on the state map itself.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Compositions.Topology
  alias Atelier.Config
  alias Atelier.Engine.State
  alias Atelier.Schema.Run
  alias Atelier.Subject

  @type outcome ::
          {:advanced, Run.t()}
          | {:done, Run.t()}
          | {:gated, Run.t(), map()}
          | {:failed, Run.t(), map(), term()}

  @doc """
  Begin a run of `version` over `input`.

  The run row is the composition run; each node's run points back at it.
  """
  @spec start(map(), map(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def start(version, input, opts \\ []) do
    subject =
      Keyword.get_lazy(opts, :subject, fn -> Subject.composition(version.composition_id) end)

    execution = %{
      "composition_version_id" => version.id,
      "pattern" => version.pattern,
      "state" => State.new(input),
      "completed" => %{},
      "iterations" => %{},
      "approved" => [],
      "log" => [],
      "mode" => to_string(Keyword.get(opts, :mode, :replay)),
      "trusted" => Keyword.get(opts, :trusted, false) == true,
      "tool_stubs" => Keyword.get(opts, :tool_stubs, %{}),
      "max_concurrency" => Keyword.get(opts, :max_concurrency)
    }

    attrs =
      subject
      |> Subject.columns()
      |> Map.merge(%{
        status: "running",
        mode: execution["mode"],
        request: %{},
        execution: execution,
        seq: next_seq(subject),
        target_kind: "composition_version",
        target_ref: to_string(version.version)
      })

    %Run{}
    |> Run.changeset(attrs)
    |> repo().insert()
  end

  @doc """
  The nodes that could run right now.

  A node is ready when every node with an edge into it has completed, it has
  not completed itself, nothing holds its claim, and its gate — if it has one —
  has been approved. Zero, one, or several: a chain's ready set is never more
  than one, which is why hand-written chain loops read the same as they did.
  """
  @spec ready(Run.t()) :: [map()]
  def ready(%Run{} = run) do
    topology = topology(run)
    completed = run.execution["completed"] || %{}
    approved = run.execution["approved"] || []
    claimed = claimed_node_ids(run)

    Enum.filter(Topology.nodes(topology), fn node ->
      id = node["id"]

      not Map.has_key?(completed, id) and
        id not in claimed and
        Enum.all?(Topology.predecessors(topology, id), &Map.has_key?(completed, &1)) and
        gate_open?(node, approved)
    end)
  end

  @doc "Run every node that is ready, at once. See the moduledoc on concurrency."
  @spec advance(Run.t(), keyword()) :: outcome()
  def advance(%Run{} = run, opts \\ []) do
    case ready(run) do
      [] -> finish(run)
      [node] -> advance(run, node, opts)
      nodes -> advance_many(run, nodes, opts)
    end
  end

  @doc "Run one named node, claiming it first."
  @spec advance(Run.t(), map(), keyword()) :: outcome()
  def advance(%Run{} = run, node, opts) when is_map(node) do
    case claim(run, node) do
      {:ok, claim_run} ->
        case execute(run, node, claim_run, opts) do
          {:ok, produced} -> apply_result(run, node, claim_run, produced)
          {:error, reason} -> fail(run, node, claim_run, reason)
        end

      :taken ->
        # Somebody else has it. Not an error: the other driver will record it,
        # and the caller's next `ready/1` will reflect that.
        {:advanced, reload(run)}
    end
  end

  @doc "Approve one gated node. Approval is per node, never for the run."
  @spec approve(Run.t(), map() | String.t(), term()) :: {:ok, Run.t()} | {:error, term()}
  def approve(%Run{} = run, node_or_id, actor) do
    id = if is_map(node_or_id), do: node_or_id["id"], else: node_or_id
    approved = Enum.uniq([id | run.execution["approved"] || []])

    execution =
      run.execution
      |> Map.put("approved", approved)
      |> Map.put("approved_by", Map.put(run.execution["approved_by"] || %{}, id, actor_id(actor)))

    save(run, %{execution: execution, status: "running"})
  end

  @doc "Run to the end, or to the first gate that is not open."
  @spec run(map(), map(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def run(version, input, opts \\ []) do
    with {:ok, run} <- start(version, input, opts), do: drive(run, opts)
  end

  @doc """
  Clear a failure so the failed node can be tried again.

  The failed node run stays: it is what happened, and a retry that erased the
  attempt before it would make the record a lie.
  """
  @spec retry(Run.t()) :: Run.t()
  def retry(%Run{status: "error"} = run) do
    {:ok, run} = save(run, %{status: "running", error: nil})
    run
  end

  def retry(%Run{} = run), do: run

  @doc "Every node run of a composition run, in the order they were recorded."
  @spec node_runs(Run.t()) :: [Run.t()]
  def node_runs(%Run{id: id}) do
    Run
    |> where([r], r.parent_run_id == ^id)
    |> order_by([r], asc: r.seq)
    |> repo().all()
  end

  ## The loop ------------------------------------------------------------------

  defp drive(run, opts) do
    case advance(run, opts) do
      {:advanced, next} -> drive(next, opts)
      {:done, finished} -> {:ok, finished}
      {:gated, gated, _node} -> {:ok, gated}
      {:failed, failed, _node, _reason} -> {:ok, failed}
    end
  end

  # A fan-out. The nodes run at once; the merge is single-threaded, because two
  # nodes writing disjoint keys would still race on the map.
  defp advance_many(run, nodes, opts) do
    max = run.execution["max_concurrency"] || Keyword.get(opts, :max_concurrency) || length(nodes)
    owner = self()

    results =
      nodes
      |> Task.async_stream(
        fn node ->
          allow_sandbox(owner)

          case claim(run, node) do
            {:ok, claim_run} -> {node, claim_run, execute(run, node, claim_run, opts)}
            :taken -> {node, nil, :taken}
          end
        end,
        max_concurrency: max,
        ordered: true,
        timeout: Keyword.get(opts, :timeout, :infinity)
      )
      |> Enum.map(fn {:ok, result} -> result end)

    Enum.reduce_while(results, {:advanced, reload(run)}, fn
      {_node, _claim, :taken}, acc ->
        {:cont, acc}

      {node, claim_run, {:ok, produced}}, {_, acc_run} ->
        case apply_result(acc_run, node, claim_run, produced) do
          {:advanced, next} -> {:cont, {:advanced, next}}
          other -> {:halt, other}
        end

      {node, claim_run, {:error, reason}}, {_, acc_run} ->
        {:halt, fail(acc_run, node, claim_run, reason)}
    end)
  end

  ## Claiming ------------------------------------------------------------------

  defp claim(run, node) do
    iteration = (get_in(run.execution, ["iterations", node["id"]]) || 0) + 1

    attrs =
      run
      |> Subject.of()
      |> Subject.columns()
      |> Map.merge(%{
        status: "running",
        mode: run.execution["mode"],
        request: %{},
        seq: next_seq(Subject.of(run)),
        parent_run_id: run.id,
        node_id: node["id"],
        iteration: iteration,
        predecessor_run_ids: predecessor_run_ids(run, node),
        label: label(node, iteration)
      })

    case %Run{} |> Run.changeset(attrs) |> repo().insert() do
      {:ok, claim_run} -> {:ok, claim_run}
      {:error, %Ecto.Changeset{errors: errors}} -> if taken?(errors), do: :taken, else: :taken
    end
  end

  defp taken?(errors),
    do: Enum.any?(errors, fn {field, _} -> field in [:parent_run_id, :node_id, :iteration] end)

  defp claimed_node_ids(run) do
    Run
    |> where([r], r.parent_run_id == ^run.id and r.status == "running")
    |> select([r], r.node_id)
    |> repo().all()
  end

  defp predecessor_run_ids(run, node) do
    ids = Topology.predecessors(topology(run), node["id"])

    Run
    |> where([r], r.parent_run_id == ^run.id and r.node_id in ^ids)
    |> select([r], r.id)
    |> repo().all()
  end

  ## Executing one node --------------------------------------------------------

  defp execute(run, node, claim_run, opts) do
    inputs = State.read(run.execution["state"] || %{}, node)

    case Atelier.Engine.Node.run(run, node, claim_run, inputs, opts) do
      {:ok, produced} -> {:ok, produced}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_result(run, node, claim_run, produced) do
    case State.merge(run.execution["state"] || %{}, node, produced) do
      {:ok, state} ->
        id = node["id"]
        iteration = claim_run.iteration

        execution =
          run.execution
          |> Map.put("state", state)
          |> put_in_map("completed", id, iteration)
          |> put_in_map("iterations", id, iteration)
          |> Map.update("log", [], &(&1 ++ [%{"node" => id, "iteration" => iteration}]))

        {:ok, run} = save(run, %{execution: execution})
        {:ok, _} = save(claim_run, %{status: "completed"})

        case ready(run) do
          [] -> finish(run)
          _ -> {:advanced, run}
        end

      {:error, reason} ->
        fail(run, node, claim_run, reason)
    end
  end

  defp fail(run, node, claim_run, reason) do
    if claim_run, do: save(claim_run, %{status: "error", error: to_string_reason(reason)})

    {:ok, failed} =
      save(run, %{
        status: "error",
        error: "#{node["label"] || node["id"]}: #{to_string_reason(reason)}"
      })

    {:failed, failed, node, reason}
  end

  defp finish(run) do
    topology = topology(run)
    completed = run.execution["completed"] || %{}

    gated =
      Enum.find(Topology.nodes(topology), fn node ->
        not Map.has_key?(completed, node["id"]) and
          not gate_open?(node, run.execution["approved"] || []) and
          Enum.all?(Topology.predecessors(topology, node["id"]), &Map.has_key?(completed, &1))
      end)

    cond do
      gated ->
        {:ok, run} = save(run, %{status: "gated"})
        {:gated, run, gated}

      map_size(completed) == length(Topology.nodes(topology)) ->
        {:ok, run} = save(run, %{status: "completed"})
        {:done, run}

      true ->
        {:ok, run} = save(run, %{status: "completed"})
        {:done, run}
    end
  end

  ## Helpers -------------------------------------------------------------------

  # A gate holds its own node. Approving one never opens another, which is the
  # difference from the chain runner it replaces.
  defp gate_open?(node, approved), do: node["gate"] != "approval" or node["id"] in approved

  defp topology(run) do
    version_id = run.execution["composition_version_id"]
    repo().get(Atelier.Schema.CompositionVersion, version_id).topology
  end

  defp label(node, 1), do: node["label"] || node["id"]
  defp label(node, iteration), do: "#{node["label"] || node["id"]} (visit #{iteration})"

  defp put_in_map(execution, key, id, value),
    do: Map.update(execution, key, %{id => value}, &Map.put(&1, id, value))

  defp reload(run), do: repo().get(Run, run.id)

  defp save(run, attrs), do: run |> Run.changeset(attrs) |> repo().update()

  defp next_seq(subject) do
    Run
    |> where(^Subject.where(subject))
    |> select([r], max(r.seq))
    |> repo().one()
    |> case do
      nil -> 0
      max -> max + 1
    end
  end

  defp actor_id(%{id: id}), do: id
  defp actor_id(actor) when is_binary(actor), do: actor
  defp actor_id(_), do: nil

  defp to_string_reason(reason) when is_binary(reason), do: reason
  defp to_string_reason(reason), do: inspect(reason)

  # Under Ecto's sandbox a spawned task has no connection unless it is given
  # one. In shared mode it inherits; in ownership mode it does not, and a
  # fan-out would fail for a reason that has nothing to do with the engine.
  defp allow_sandbox(owner) do
    repo = repo()

    if function_exported?(Ecto.Adapters.SQL.Sandbox, :allow, 3) do
      try do
        Ecto.Adapters.SQL.Sandbox.allow(repo, owner, self())
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end

    :ok
  end

  defp repo, do: Config.repo!()
end

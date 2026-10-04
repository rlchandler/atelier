defmodule Atelier.Store.Ecto do
  @moduledoc """
  `Atelier.Store` over the host's own database.

  What every in-process caller uses, and what the runner API serves: the
  controller in `atelier_web` decodes a request, calls this, and encodes the
  answer. So a runner across a network and the engine in this BEAM are held to
  the same code, not to two implementations that happen to agree.

  Everything a remote caller could race on is decided here, inside the
  database: `seq` is allocated on insert, a claim is one transaction, a stale
  write is detected by `lock_version` rather than discovered later as a missing
  node.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Store

  import Ecto.Query

  alias Atelier.Blobs
  alias Atelier.Compositions
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Observability
  alias Atelier.Schema.CompositionVersion
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Schema.TestResult
  alias Atelier.Schema.TestRun
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tools
  alias Atelier.Traces

  # Two inserts racing for one subject's next `seq` — the nodes of one fan-out,
  # or two runners recording at once. Bounded by how many writers there are;
  # generous rather than tuned, because one extra attempt costs one insert.
  @seq_retries 20

  @impl true
  def local?, do: true

  @impl true
  def allow(owner, child) do
    # Under Ecto's sandbox a spawned task has no connection unless it is given
    # one. In shared mode it inherits; in ownership mode it does not, and a
    # fan-out would fail for a reason that has nothing to do with the engine.
    if Code.ensure_loaded?(Ecto.Adapters.SQL.Sandbox) and
         function_exported?(Ecto.Adapters.SQL.Sandbox, :allow, 3) do
      try do
        Ecto.Adapters.SQL.Sandbox.allow(repo(), owner, child)
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end

    :ok
  end

  ## Definitions ---------------------------------------------------------------

  @impl true
  def live_definition(agent_key) do
    case Definitions.active_definition(agent_key) do
      {:ok, definition, _version} -> {:ok, definition}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def version_definition(agent_key, version) when is_integer(version) do
    with %{definition: stored} <- Definitions.get_version(agent_key, version),
         {:ok, definition} <- Definition.from_map(stored) do
      {:ok, definition}
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def node_definition(composition_key, agent_key) do
    case Compositions.node_definition(composition_key, agent_key) do
      %Definition{} = definition -> {:ok, definition}
      nil -> {:error, :not_found}
    end
  end

  ## Compositions --------------------------------------------------------------

  @impl true
  def composition_version(id) do
    found(cast_id(id) && repo().get(CompositionVersion, id))
  end

  @impl true
  def active_composition_version(key), do: found(Compositions.active_version(key))

  ## Runs ----------------------------------------------------------------------

  @impl true
  def get_run(id), do: found(cast_id(id) && repo().get(Run, id))

  @impl true
  def record_run(attrs) do
    attrs = Map.new(attrs)

    case attrs[:id] && repo().get(Run, attrs[:id]) do
      nil ->
        insert_run(attrs, 0)

      # The engine claims a node by inserting its run row, then runs it. That
      # row *is* the node's run, so this records into it rather than leaving a
      # claim and a result side by side pretending to be two things. `seq` and
      # the label the claim gave it stay.
      existing ->
        existing
        |> Run.changeset(Map.drop(attrs, [:id, :seq]) |> keep_label(existing))
        |> Ecto.Changeset.optimistic_lock(:lock_version)
        |> repo().update()
    end
  end

  defp keep_label(attrs, %Run{label: label}) when is_binary(label),
    do: Map.put_new(attrs, :label, label)

  defp keep_label(attrs, _existing), do: attrs

  defp insert_run(attrs, retries) do
    subject = Subject.of(attrs)

    full =
      attrs
      |> Map.put_new_lazy(:seq, fn -> next_seq(subject) end)
      |> Map.put_new_lazy(:label, fn -> sample_label(subject, attrs) end)

    changeset = Run.changeset(%Run{id: attrs[:id]}, Map.delete(full, :id))

    case repo().insert(changeset) do
      {:ok, run} ->
        {:ok, run}

      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        cond do
          seq_race?(errors) and not Map.has_key?(attrs, :seq) and retries < @seq_retries ->
            insert_run(attrs, retries + 1)

          true ->
            {:error, changeset}
        end
    end
  rescue
    # A retried request whose first attempt landed between the read above and
    # this insert. The primary key is not a declared constraint, so it raises.
    error in Ecto.ConstraintError ->
      if attrs[:id] && error.constraint =~ "pkey",
        do: record_run(attrs),
        else: reraise(error, __STACKTRACE__)
  end

  @impl true
  def update_run(%Run{id: id, lock_version: version}, attrs) do
    case repo().get(Run, id) do
      nil ->
        {:error, :not_found}

      stored ->
        # The caller's idea of the version, not the stored one: that comparison
        # is the whole check.
        %{stored | lock_version: version || stored.lock_version}
        |> Run.changeset(Map.new(attrs))
        |> Ecto.Changeset.optimistic_lock(:lock_version)
        |> repo().update()
    end
  rescue
    Ecto.StaleEntryError -> {:error, :stale}
  end

  @impl true
  def claim_node(%Run{} = run, claim) do
    claim = Map.new(claim)

    # A claim that names its own id and already landed — a request retried after
    # its answer was lost — is answered with itself, not `:taken`.
    case claim[:id] && repo().get(Run, claim[:id]) do
      %Run{parent_run_id: parent} = existing when parent == run.id -> {:ok, existing}
      _ -> claim_node(run, claim, 0)
    end
  end

  # One transaction holding the composition run's row lock, so every claim on a
  # run is decided against the same truth. Without the lock there was a gap: a
  # claimant read the run before another driver marked a node completed, then
  # numbered its visit after that driver had closed its attempt — saw a settled
  # attempt, took visit 2, and ran a finished node a second time. With it, the
  # completion either landed before this claim looked (and the node is taken) or
  # waits until this claim is decided (and the attempt it is closing still reads
  # as running, which collides).
  #
  # A `seq` collision aborts the transaction it happens in, so the retry is of
  # the whole claim, not of the insert.
  defp claim_node(run, claim, retries) do
    result =
      repo().transaction(fn ->
        # Postgres holds the row; SQLite's single writer already serializes the
        # whole transaction, which begins IMMEDIATE (`Atelier.Dialect.SQLite`).
        stored =
          Run
          |> where([r], r.id == ^run.id)
          |> Atelier.Dialect.current().claim_lock()
          |> repo().one()

        case next_visit(stored, claim.node_id) do
          :taken -> :taken
          iteration -> insert_claim(stored, claim, iteration)
        end
      end)

    finish_claim(result, run, claim, retries)
  end

  defp insert_claim(stored, claim, iteration) do
    attrs =
      stored
      |> Subject.of()
      |> Subject.columns()
      |> Map.merge(%{
        status: "running",
        mode: claim[:mode],
        request: %{},
        parent_run_id: stored.id,
        node_id: claim.node_id,
        iteration: iteration,
        predecessor_run_ids: predecessor_run_ids(stored, claim[:predecessors] || []),
        label: claim_label(claim, iteration),
        runner: claim[:runner],
        seq: next_seq(Subject.of(stored))
      })

    case %Run{id: claim[:id]} |> Run.changeset(attrs) |> repo().insert() do
      {:ok, claim_run} -> {:ok, claim_run}
      {:error, changeset} -> repo().rollback(changeset)
    end
  end

  defp finish_claim(result, run, claim, retries) do
    case result do
      {:ok, :taken} ->
        :taken

      {:ok, {:ok, claim_run}} ->
        {:ok, claim_run}

      # Three outcomes, and telling them apart is the whole point. A collision on
      # `(parent_run_id, node_id, iteration)` is another driver holding this
      # node. A collision on `seq` is two claims picking the same number at the
      # same moment — nothing to do with this node, and worth simply trying
      # again. Anything else is a real failure.
      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        cond do
          taken?(errors) -> :taken
          seq_race?(errors) and retries < @seq_retries -> claim_node(run, claim, retries + 1)
          true -> {:error, changeset}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def node_runs(run_id) do
    {:ok,
     Run
     |> where([r], r.parent_run_id == ^run_id)
     |> order_by([r], asc: r.seq)
     |> repo().all()}
  end

  # Which visit a new claim would be, or `:taken`. Read under the run's row lock.
  #
  # The node's latest attempt decides it:
  #
  #   * none — the first visit;
  #   * one still running — another driver holds the node;
  #   * one that finished but that the run has not recorded as this node's
  #     completion — another driver is between recording the node's answer
  #     (`Runs.run/4` writes into the claim row) and merging it into the run.
  #     Treating that as settled let a second driver run a finished node again;
  #   * one that failed, or that completed and was rewound since — the next
  #     visit, numbered after it.
  #
  # A node the run already records as completed is taken, whatever its rows say.
  defp next_visit(nil, _node_id), do: :taken

  defp next_visit(run, node_id) do
    execution = run.execution || %{}

    if Map.has_key?(execution["completed"] || %{}, node_id) do
      :taken
    else
      latest =
        Run
        |> where([r], r.parent_run_id == ^run.id and r.node_id == ^node_id)
        |> order_by([r], desc: r.iteration)
        |> limit(1)
        |> repo().one()

      merged = (execution["iterations"] || %{})[node_id]

      cond do
        is_nil(latest) -> 1
        latest.status == "running" -> :taken
        latest.status == "completed" and merged != latest.iteration -> :taken
        true -> latest.iteration + 1
      end
    end
  end

  defp predecessor_run_ids(_run, []), do: []

  defp predecessor_run_ids(run, node_ids) do
    Run
    |> where([r], r.parent_run_id == ^run.id and r.node_id in ^node_ids)
    |> select([r], r.id)
    |> repo().all()
  end

  defp claim_label(claim, 1), do: claim[:label] || claim.node_id
  defp claim_label(claim, iteration), do: "#{claim[:label] || claim.node_id} (visit #{iteration})"

  defp taken?(errors),
    do: Enum.any?(errors, fn {field, _} -> field in [:parent_run_id, :node_id, :iteration] end)

  # `unique_index(:atelier_runs, [:composition_id, :seq])` — and the agent and
  # tool equivalents — so the reported field is the subject's, not `:seq`.
  defp seq_race?(errors) do
    Enum.any?(errors, fn {field, _} ->
      field in [:seq, :composition_id, :agent_id, :tool_name]
    end)
  end

  defp next_seq(nil), do: 1

  defp next_seq(%Subject{} = subject) do
    query = from(r in Run, where: ^Subject.where(subject), select: max(r.seq))
    (repo().one(query) || 0) + 1
  end

  # A re-run of an identical definition against an identical input is a sample,
  # and saying so in the label is what stops it reading as a separate finding.
  # Only a run of a definition is a sample of anything: a composition run or a
  # claim has no hash, and is named by what it is rather than by how many times.
  defp sample_label(nil, _attrs), do: nil
  defp sample_label(_subject, %{definition_hash: nil}), do: nil
  defp sample_label(_subject, attrs) when not is_map_key(attrs, :definition_hash), do: nil

  defp sample_label(subject, attrs) do
    hash = attrs[:definition_hash]
    fixture_id = attrs[:fixture_id]

    count =
      repo().one(
        from(r in Run,
          where: ^Subject.where(subject),
          where: r.definition_hash == ^hash and is_nil(r.iteration),
          where: ^fixture_match(fixture_id),
          select: count(r.id)
        )
      )

    if count > 0, do: "sample #{count + 1}", else: "run"
  end

  defp fixture_match(nil), do: dynamic([r], is_nil(r.fixture_id))
  defp fixture_match(id), do: dynamic([r], r.fixture_id == ^id)

  ## Inputs and the catalog ---------------------------------------------------

  @impl true
  def get_fixture(id), do: found(cast_id(id) && Fixtures.get(id))

  @impl true
  def tool_contracts(names) do
    {:ok, names |> Enum.uniq() |> Enum.map(&Tools.get/1) |> Enum.reject(&is_nil/1)}
  end

  ## Traces --------------------------------------------------------------------

  @impl true
  def write_trace_events(events) do
    with {:ok, written} <- Traces.write_batch(events) do
      broadcast(written)
      {:ok, length(written)}
    end
  rescue
    # An event no schema accepts raises inside the transaction. The caller —
    # the Collector — retries the batch one event at a time to find it.
    error -> {:error, Exception.message(error)}
  end

  # The live screens hear about an event from the side that stored it, so a
  # runner across a network does not have to be in this cluster for a trace
  # page to update.
  defp broadcast([]), do: :ok

  defp broadcast(events) do
    if Config.pubsub() do
      Enum.each(events, fn event ->
        Traces.broadcast(Traces.topic(event.trace_id), {:event, event})
      end)

      events
      |> Enum.map(& &1.trace_id)
      |> Enum.uniq()
      |> Enum.each(fn trace_id ->
        case Traces.get(trace_id) do
          nil -> :ok
          trace -> Traces.broadcast(Traces.index_topic(), {:trace, trace})
        end
      end)
    end

    :ok
  end

  @impl true
  def next_trace_seq(trace_id), do: {:ok, Traces.next_seq(trace_id)}

  @impl true
  def record_trace_drops(trace_id, count), do: Traces.record_drops(trace_id, count)

  ## Switches ------------------------------------------------------------------

  @impl true
  def observability_overrides, do: {:ok, Observability.overrides()}

  ## Files ---------------------------------------------------------------------

  @impl true
  def put_file(path, content, meta) do
    with {:ok, file} <- Blobs.store(path, content, Map.new(meta)) do
      {:ok, Map.take(file, [:id, :trace_id, :run_id, :path, :sha256, :size, :content_type])}
    end
  end

  ## Suites --------------------------------------------------------------------

  @impl true
  def suite_subjects do
    agents = for agent <- Definitions.list_agents(), do: Subject.agent(agent)
    tools = for contract <- Tools.list(), do: Subject.tool(contract.name)
    compositions = for composition <- Compositions.list(), do: Subject.composition(composition)

    {:ok, Enum.filter(agents ++ tools ++ compositions, &(Tests.list(&1) != []))}
  end

  @impl true
  def suite_manifest(:tools) do
    cases = Tests.list_tool_cases()
    {:ok, manifest(:tools, cases, nil, nil, nil)}
  end

  def suite_manifest(%Subject{kind: :tool, id: name} = subject) do
    cases = Tests.list_tool_cases(name)
    {:ok, manifest(subject, cases, nil, Tools.get(name), nil)}
  end

  def suite_manifest(%Subject{} = subject) do
    cases = Tests.list(subject)

    # A revision names a case set so a publish gate can say which one it
    # checked. Failing to mint one is a run without it, not a failed suite.
    revision_id =
      case Tests.current_revision(subject) do
        {:ok, revision} -> revision.id
        {:error, _reason} -> nil
      end

    {live, version_id} = live_target(subject)
    {:ok, manifest(subject, cases, revision_id, live, version_id)}
  end

  defp manifest(subject, cases, revision_id, live, version_id) do
    fixture_ids = cases |> Enum.map(& &1.fixture_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    fixtures =
      if fixture_ids == [],
        do: %{},
        else: repo().all(from(f in Fixture, where: f.id in ^fixture_ids)) |> Map.new(&{&1.id, &1})

    %{
      subject: subject,
      cases: cases,
      fixtures: fixtures,
      revision_id: revision_id,
      live: live,
      live_version_id: version_id
    }
  end

  defp live_target(%Subject{kind: :agent} = subject) do
    with %{key: key} <- subject.id && repo().get(Atelier.Schema.Agent, subject.id),
         {:ok, definition, version} <- Definitions.active_definition(key) do
      {definition, version.id}
    else
      _ -> {nil, nil}
    end
  end

  defp live_target(%Subject{kind: :composition} = subject) do
    with %{key: key} <- subject.id && repo().get(Atelier.Schema.Composition, subject.id),
         %CompositionVersion{} = version <- Compositions.active_version(key) do
      {version, version.id}
    else
      _ -> {nil, nil}
    end
  end

  @impl true
  def record_test_run(attrs, results) do
    attrs = Map.new(attrs)

    case attrs[:id] && repo().get(TestRun, attrs[:id]) do
      # A retried request whose first attempt landed: answer what is stored.
      %TestRun{} = existing ->
        {:ok, existing,
         repo().all(
           from(r in TestResult, where: r.test_run_id == ^existing.id, order_by: r.inserted_at)
         )}

      nil ->
        repo().transaction(fn ->
          with {:ok, test_run} <-
                 %TestRun{id: attrs[:id]}
                 |> TestRun.changeset(Map.delete(attrs, :id))
                 |> repo().insert(),
               {:ok, stored} <- insert_results(test_run, results) do
            {test_run, stored}
          else
            {:error, reason} -> repo().rollback(reason)
          end
        end)
        |> case do
          {:ok, {test_run, stored}} -> {:ok, test_run, stored}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp insert_results(test_run, results) do
    Enum.reduce_while(results, {:ok, []}, fn result, {:ok, acc} ->
      result = Map.new(result)

      %TestResult{}
      |> TestResult.changeset(%{
        test_run_id: test_run.id,
        test_case_id: result[:test_case_id],
        outcome: result[:outcome],
        samples_run: result[:samples_run],
        samples_passed: result[:samples_passed],
        assertion_results: result[:assertion_results],
        run_ids: result[:run_ids],
        required: result[:required]
      })
      |> repo().insert()
      |> case do
        {:ok, row} -> {:cont, {:ok, [row | acc]}}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  ## Helpers -------------------------------------------------------------------

  defp found(nil), do: {:error, :not_found}
  defp found(false), do: {:error, :not_found}
  defp found(row), do: {:ok, row}

  # A malformed id is "not there", not a cast error three frames deep.
  defp cast_id(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp cast_id(_id), do: nil

  defp repo, do: Config.repo!()
end

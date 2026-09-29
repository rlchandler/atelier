defmodule Atelier.Tests do
  @moduledoc """
  The regression library: cases, suites, and running them.

  The point of the whole thing is that a test written during one afternoon's
  experiment keeps running a year later, against every version since, without
  anyone remembering it exists. Two consequences follow.

  **Cases come from work already being done.** `promote_run/2` turns a run you
  just did into a case, freezing its input and letting you attach assertions.
  Authoring a case from a fixture and an expected output is the other path, and
  neither is the only one.

  **The whole library runs, not just the newest case.** A suite that checked only
  the most recent change would be a smoke test with extra steps. A *selection*
  can be run while iterating, and is recorded as partial so it is never
  mistaken for the suite.

  Cases belong to a subject — an agent, a tool, or a chain — and every
  function here that takes an agent id takes an `Atelier.Subject` too.

  Internal. The public API is `Atelier`.
  """

  # Only `from`: a blanket import brings in `Ecto.Query.update/2`, which
  # shadows this module's own `update/2` and fails at compile time in a way that
  # points at the query rather than at the collision.
  import Ecto.Query, only: [from: 2, dynamic: 2]

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Schema.Run
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.TestResult
  alias Atelier.Schema.TestRun
  alias Atelier.Schema.TestSuiteRevision
  alias Atelier.Subject

  @doc "Cases for a subject, oldest first. Retired ones are omitted unless asked for."
  @spec list(Subject.t() | String.t(), keyword()) :: [TestCase.t()]
  def list(subject_or_id, opts \\ []) do
    subject = Subject.from(subject_or_id)

    query =
      from(c in TestCase, where: ^Subject.where(subject), order_by: [asc: c.inserted_at])

    query =
      if Keyword.get(opts, :include_retired, false),
        do: query,
        else: from(c in query, where: c.status != "retired")

    repo().all(query)
  end

  @doc """
  Tool cases — the ones belonging to no agent.

  A tool is a shared thing several agents call, so hanging its cases off whichever
  agent happened to be open would make them look like that agent's business.
  """
  @spec list_tool_cases(String.t() | nil) :: [TestCase.t()]
  def list_tool_cases(tool_name \\ nil) do
    query =
      from(c in TestCase,
        where: c.subject == "tool" and c.status != "retired",
        order_by: [asc: c.tool_name, asc: c.inserted_at]
      )

    query = if tool_name, do: from(c in query, where: c.tool_name == ^tool_name), else: query

    repo().all(query)
  end

  @doc """
  Cases of one class.

  `:stubbed` is the population `mix atelier.test` runs and the one CI covers.
  `:integration` executes real tools and runs only when a person asks — never in
  CI, never on a schedule, because a thing that executes tools on a timer is a
  thing that will one day execute them during an incident.
  """
  @spec by_class(Subject.t() | String.t(), :replay | :stubbed | :integration) :: [TestCase.t()]
  def by_class(subject_or_id, class) do
    subject_or_id
    |> list()
    |> Enum.filter(&(TestCase.run_mode(&1) == class))
  end

  @doc "The cases that would block a publish — required and not quarantined."
  @spec blocking(String.t() | Subject.t()) :: [TestCase.t()]
  def blocking(subject_or_id) do
    subject = Subject.from(subject_or_id)

    # Required means required *stubbed*. CI cannot execute `run_opentofu`, so a
    # required integration case would make publishing depend on something CI
    # cannot do — the gate would either block forever or be quietly bypassed,
    # and both are worse than the gate covering less.
    scope = Subject.where(subject)

    required =
      dynamic(
        [c],
        ^scope and c.required == true and c.status == "active" and
          c.test_class != "integration"
      )

    repo().all(from(c in TestCase, where: ^required, order_by: [asc: c.inserted_at]))
  end

  @doc "One case, or nil."
  @spec get(String.t()) :: TestCase.t() | nil
  def get(id), do: repo().get(TestCase, id)

  @doc """
  Author a case.

  Authoring, so it needs `:draft`. A case decides whether a change may publish —
  `blocking/1` feeds the gate — so writing one is a change to the gate.
  """
  @spec create(map(), Actor.t()) ::
          {:ok, TestCase.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create(attrs, %Actor{} = actor) do
    authorized(actor, fn ->
      %TestCase{}
      |> TestCase.changeset(attrs)
      |> repo().insert()
    end)
  end

  @doc "Author a case for a subject: the subject's columns are filled in."
  @spec create(Subject.t(), map(), Actor.t()) ::
          {:ok, TestCase.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create(%Subject{} = subject, attrs, %Actor{} = actor) do
    attrs
    |> stringify()
    |> Map.merge(stringify(Subject.columns(subject)))
    |> create(actor)
  end

  @doc "Update a case's assertions, sampling, or requirement."
  @spec update(TestCase.t(), map(), Actor.t()) ::
          {:ok, TestCase.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def update(%TestCase{} = test_case, attrs, %Actor{} = actor) do
    authorized(actor, fn ->
      test_case
      |> TestCase.changeset(attrs)
      |> repo().update()
    end)
  end

  @doc """
  Turn a run into a case.

  The run's input becomes the case's input, and the caller supplies assertions —
  because what mattered about that answer is a judgement only a person can make.
  This is the path that makes a library accumulate: cases come out of work
  already happening, not from a separate authoring session nobody schedules.
  """
  @spec promote_run(Run.t(), map(), Actor.t()) :: {:ok, TestCase.t()} | {:error, term()}
  def promote_run(%Run{} = run, attrs, %Actor{} = actor) do
    subject_columns =
      case Subject.of(run) do
        nil -> %{}
        subject -> stringify(Subject.columns(subject))
      end

    attrs
    |> stringify()
    |> Map.merge(subject_columns)
    |> Map.merge(%{"fixture_id" => run.fixture_id, "origin" => "promoted"})
    |> Map.put_new("test_class", to_string(run.mode || "stubbed"))
    |> create(actor)
  end

  @doc """
  Retire a case, with a reason.

  Recorded rather than deleted. A library nobody can prune becomes a library
  everybody ignores, but a case that vanishes takes the reason it existed with it.
  """
  @spec retire(TestCase.t(), String.t(), Actor.t()) ::
          {:ok, TestCase.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def retire(%TestCase{} = test_case, reason, %Actor{} = actor) do
    update(
      test_case,
      %{
        status: "retired",
        retired_at: DateTime.utc_now(),
        retired_reason: reason
      },
      actor
    )
  end

  @doc """
  Quarantine a case by hand, with a reason.

  A demotion, not a mute: it keeps running and reporting, it just stops
  blocking. The sweep does this automatically for a case that flaps; this is
  for the person who already knows the case is untrustworthy and does not want
  to wait for it to prove it.
  """
  @spec quarantine(TestCase.t(), String.t(), Actor.t()) ::
          {:ok, TestCase.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def quarantine(%TestCase{} = test_case, reason, %Actor{} = actor) do
    update(
      test_case,
      %{
        status: "quarantined",
        quarantined_at: DateTime.utc_now(),
        quarantine_reason: reason
      },
      actor
    )
  end

  # Every write here is authoring. `:forbidden` rather than a raise, because a
  # screen has to be able to say no without crashing the LiveView that asked.
  defp authorized(%Actor{} = actor, fun) do
    if Actor.can?(actor, :draft), do: fun.(), else: {:error, :forbidden}
  end

  @doc """
  Freeze the current case set as a numbered revision.

  Reuses the latest revision when the set has not changed, so re-running a suite
  does not mint a revision per run — a revision is meant to identify a set, not a
  moment.
  """
  @spec current_revision(Subject.t() | String.t()) ::
          {:ok, TestSuiteRevision.t()} | {:error, term()}
  def current_revision(subject_or_id) do
    subject = Subject.from(subject_or_id)
    ids = subject |> list() |> Enum.map(& &1.id) |> Enum.sort()
    hash = Atelier.Definition.content_hash(%{"cases" => ids})

    case latest_revision(subject) do
      %TestSuiteRevision{content_hash: ^hash} = existing ->
        {:ok, existing}

      latest ->
        %TestSuiteRevision{}
        |> TestSuiteRevision.changeset(
          Map.merge(Subject.columns(subject), %{
            revision: (latest && latest.revision + 1) || 1,
            case_ids: ids
          })
        )
        |> repo().insert()
    end
  end

  defp latest_revision(subject) do
    repo().one(
      from(r in TestSuiteRevision,
        where: ^Subject.where(subject),
        order_by: [desc: r.revision],
        limit: 1
      )
    )
  end

  ## Suite runs ---------------------------------------------------------------

  @doc """
  Suite runs for a subject, newest first.

  Options: `:limit`, and `:target` — `{kind, ref}` — to see only the runs
  against one draft or one version.
  """
  @spec list_runs(Subject.t() | String.t(), keyword()) :: [TestRun.t()]
  def list_runs(subject_or_id, opts \\ []) do
    subject = Subject.from(subject_or_id)

    query =
      from(r in TestRun, where: ^Subject.where(subject), order_by: [desc: r.inserted_at])

    query =
      case Keyword.get(opts, :target) do
        {kind, ref} ->
          from(r in query,
            where: r.target_kind == ^to_string(kind) and r.target_ref == ^to_string(ref)
          )

        nil ->
          query
      end

    query =
      case Keyword.get(opts, :limit) do
        nil -> query
        limit -> from(r in query, limit: ^limit)
      end

    repo().all(query)
  end

  @doc "One suite run with its results under `:results`, or nil."
  @spec get_run(String.t()) :: TestRun.t() | nil
  def get_run(id) do
    case repo().get(TestRun, id) do
      nil -> nil
      test_run -> Map.put(test_run, :results, results(test_run))
    end
  end

  @doc "How each case fared in one suite run, in the order they ran."
  @spec results(TestRun.t()) :: [TestResult.t()]
  def results(%TestRun{id: id}) do
    repo().all(from(r in TestResult, where: r.test_run_id == ^id, order_by: [asc: r.inserted_at]))
  end

  @doc "The most recent result for each of these cases, keyed by case id."
  @spec latest_results([TestCase.t()]) :: %{String.t() => TestResult.t()}
  def latest_results([]), do: %{}

  def latest_results(cases) do
    ids = Enum.map(cases, & &1.id)

    repo().all(
      from(r in TestResult,
        where: r.test_case_id in ^ids,
        order_by: [desc: r.inserted_at]
      )
    )
    |> Enum.reduce(%{}, fn result, acc -> Map.put_new(acc, result.test_case_id, result) end)
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp repo, do: Config.repo!()
end

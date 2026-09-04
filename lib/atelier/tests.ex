defmodule Atelier.Tests do
  @moduledoc """
  The regression library: cases, suites, and running them.

  The point of the whole thing is that a test written during one afternoon's
  experiment keeps running a year later, against every version since, without
  anyone remembering it exists. Two consequences follow.

  **Cases come from work already being done.** `promote_run/2` turns a run you
  just did into a case, freezing its input and letting you attach assertions.
  Authoring cases as a separate chore is how libraries stay empty.

  **The whole library runs, not just the newest case.** A suite that checked only
  the most recent change would be a smoke test with extra steps.

  Internal. The public API is `Atelier`.
  """

  # Only `from`: a blanket import brings in `Ecto.Query.update/2`, which
  # shadows this module's own `update/2` and fails at compile time in a way that
  # points at the query rather than at the collision.
  import Ecto.Query, only: [from: 2]

  alias Atelier.Config
  alias Atelier.Schema.Run
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.TestSuiteRevision

  @doc "Cases for an agent, oldest first. Retired ones are omitted unless asked for."
  @spec list(String.t(), keyword()) :: [TestCase.t()]
  def list(agent_id, opts \\ []) do
    query = from(c in TestCase, where: c.agent_id == ^agent_id, order_by: [asc: c.inserted_at])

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
  @spec by_class(String.t(), :stubbed | :integration) :: [TestCase.t()]
  def by_class(agent_id, class) do
    agent_id
    |> list()
    |> Enum.filter(&(TestCase.run_mode(&1) == class))
  end

  @doc "The cases that would block a publish — required and not quarantined."
  @spec blocking(String.t()) :: [TestCase.t()]
  def blocking(agent_id) do
    # Required means required *stubbed*. CI cannot execute `run_opentofu`, so a
    # required integration case would make publishing depend on something CI
    # cannot do — the gate would either block forever or be quietly bypassed,
    # and both are worse than the gate covering less.
    repo().all(
      from(c in TestCase,
        where:
          c.agent_id == ^agent_id and c.required == true and c.status == "active" and
            c.test_class != "integration",
        order_by: [asc: c.inserted_at]
      )
    )
  end

  @doc "One case, or nil."
  @spec get(String.t()) :: TestCase.t() | nil
  def get(id), do: repo().get(TestCase, id)

  @doc "Author a case."
  @spec create(map()) :: {:ok, TestCase.t()} | {:error, Ecto.Changeset.t()}
  def create(attrs) do
    %TestCase{}
    |> TestCase.changeset(attrs)
    |> repo().insert()
  end

  @doc "Update a case's assertions, sampling, or requirement."
  @spec update(TestCase.t(), map()) :: {:ok, TestCase.t()} | {:error, Ecto.Changeset.t()}
  def update(%TestCase{} = test_case, attrs) do
    test_case
    |> TestCase.changeset(attrs)
    |> repo().update()
  end

  @doc """
  Turn a run into a case.

  The run's input becomes the case's input, and the caller supplies assertions —
  because what mattered about that answer is a judgement only a person can make.
  This is the path that makes a library accumulate: cases come out of work
  already happening, not from a separate authoring session nobody schedules.
  """
  @spec promote_run(Run.t(), map()) :: {:ok, TestCase.t()} | {:error, term()}
  def promote_run(%Run{} = run, attrs) do
    create(
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.merge(%{
        "agent_id" => run.agent_id,
        "fixture_id" => run.fixture_id,
        "origin" => "promoted"
      })
    )
  end

  @doc """
  Retire a case, with a reason.

  Recorded rather than deleted. A library nobody can prune becomes a library
  everybody ignores, but a case that vanishes takes the reason it existed with it.
  """
  @spec retire(TestCase.t(), String.t()) :: {:ok, TestCase.t()} | {:error, Ecto.Changeset.t()}
  def retire(%TestCase{} = test_case, reason) do
    update(test_case, %{
      status: "retired",
      retired_at: DateTime.utc_now(),
      retired_reason: reason
    })
  end

  @doc """
  Freeze the current case set as a numbered revision.

  Reuses the latest revision when the set has not changed, so re-running a suite
  does not mint a revision per run — a revision is meant to identify a set, not a
  moment.
  """
  @spec current_revision(String.t()) :: {:ok, TestSuiteRevision.t()} | {:error, term()}
  def current_revision(agent_id) do
    ids = agent_id |> list() |> Enum.map(& &1.id) |> Enum.sort()
    hash = Atelier.Definition.content_hash(%{"cases" => ids})

    case latest_revision(agent_id) do
      %TestSuiteRevision{content_hash: ^hash} = existing ->
        {:ok, existing}

      latest ->
        %TestSuiteRevision{}
        |> TestSuiteRevision.changeset(%{
          agent_id: agent_id,
          revision: (latest && latest.revision + 1) || 1,
          case_ids: ids
        })
        |> repo().insert()
    end
  end

  defp latest_revision(agent_id) do
    repo().one(
      from(r in TestSuiteRevision,
        where: r.agent_id == ^agent_id,
        order_by: [desc: r.revision],
        limit: 1
      )
    )
  end

  defp repo, do: Config.repo!()
end

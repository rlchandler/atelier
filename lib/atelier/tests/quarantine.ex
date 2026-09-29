defmodule Atelier.Tests.Quarantine do
  @moduledoc """
  Demotes a case that cannot make up its mind.

  A case that flips between pass and fail across consecutive runs of the *same*
  definition is not reporting a regression — it is reporting noise. Left
  required, it blocks a publish at random, and the first time that happens during
  something urgent the whole suite loses its authority. A suite people stop
  trusting is worse than no suite.

  So a flapping case is demoted from required to advisory automatically, moved to
  a visible list, and **keeps running**. Quarantine is not muting: the case still
  reports, it just stops blocking. It is then either fixed — make the behaviour
  reliable, or loosen the assertion to what is actually being claimed — or retired
  explicitly, which is why the list surfaces age.

  Both thresholds are configuration rather than constants
  (`Atelier.Config.quarantine_flips/0`, `quarantine_max_age_days/0`). How
  noisy an agent is depends on the agent, and a number hardcoded here would be
  wrong for whoever installs this next.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Config
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.TestResult
  alias Atelier.Actor
  alias Atelier.Tests

  @doc """
  Demote every case whose recent history flaps, and report what changed.

  Only outcomes for the same `definition_hash` count. A case that failed on one
  definition and passed on the next is describing a change someone made, which is
  the suite working — not flakiness.
  """
  @spec sweep(String.t()) :: %{quarantined: [String.t()], overdue: [String.t()]}
  def sweep(agent_id) do
    flips = Config.quarantine_flips()

    quarantined =
      for test_case <- Tests.list(agent_id),
          test_case.status == "active",
          flapping?(test_case, flips),
          do: quarantine!(test_case, flips).name

    %{quarantined: quarantined, overdue: overdue(agent_id)}
  end

  @doc """
  Whether a case has flipped outcome across its last `flips` runs of one definition.

  `flips` consecutive alternations, not `flips` failures: a case that fails every
  time is describing a real problem and should keep blocking.
  """
  @spec flapping?(TestCase.t(), pos_integer()) :: boolean()
  def flapping?(%TestCase{} = test_case, flips \\ nil) do
    flips = flips || Config.quarantine_flips()
    history = recent_outcomes(test_case, flips + 1)

    length(history) > flips and alternating?(history)
  end

  @doc "Cases sitting in quarantine past the configured age."
  @spec overdue(String.t()) :: [String.t()]
  def overdue(agent_id) do
    cutoff = DateTime.add(DateTime.utc_now(), -Config.quarantine_max_age_days() * 86_400, :second)

    for test_case <- Tests.list(agent_id),
        test_case.status == "quarantined",
        test_case.quarantined_at && DateTime.compare(test_case.quarantined_at, cutoff) == :lt,
        do: test_case.name
  end

  @doc """
  Return a quarantined case to active duty, once whatever made it flap is fixed.

  Somebody's decision, so somebody's actor.
  """
  @spec release(TestCase.t(), Actor.t()) :: {:ok, TestCase.t()} | {:error, term()}
  def release(%TestCase{} = test_case, %Actor{} = actor) do
    Tests.update(
      test_case,
      %{
        status: "active",
        quarantined_at: nil,
        quarantine_reason: nil
      },
      actor
    )
  end

  # The sweep demotes a case because it flapped, not because anybody asked, so it
  # writes as `Actor.system/0` — authorized and recorded like any other write,
  # and still unable to approve or publish. The alternative was a write path with
  # no actor at all, which is how an authorization check becomes optional.
  defp quarantine!(test_case, flips) do
    {:ok, updated} =
      Tests.update(
        test_case,
        %{
          status: "quarantined",
          required: false,
          quarantined_at: DateTime.utc_now(),
          quarantine_reason:
            "flipped outcome across #{flips} consecutive runs of the same definition"
        },
        Actor.system()
      )

    updated
  end

  # Outcomes for this case, newest first, grouped so only same-definition runs
  # are compared.
  defp recent_outcomes(test_case, limit) do
    repo().all(
      from(r in TestResult,
        join: run in "atelier_test_runs",
        on: r.test_run_id == run.id,
        where: r.test_case_id == type(^test_case.id, :binary_id),
        order_by: [desc: r.inserted_at],
        limit: ^limit,
        select: {r.outcome, run.definition_hash}
      )
    )
    |> Enum.chunk_by(&elem(&1, 1))
    |> List.first()
    |> Kernel.||([])
    |> Enum.map(&elem(&1, 0))
  end

  defp alternating?(outcomes) do
    outcomes
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.all?(fn [a, b] -> a != b end)
  end

  defp repo, do: Config.repo!()
end

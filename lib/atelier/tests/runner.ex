defmodule Atelier.Tests.Runner do
  @moduledoc """
  Runs a suite against a definition and records what happened.

  ## Sampling, and why the threshold is not "all"

  A case may run N samples and pass on a threshold. Requiring all N would make
  the test *flakier*, not stricter — it multiplies the failure probability. For a
  behaviour the agent gets right 90% of the time, five samples all-pass succeeds
  59% of the time; five samples at four-of-five succeeds 92%.

  So the threshold converts an unanswerable question — "was it perfect this
  time" — into the one you actually have: "is it reliable enough". That makes the
  threshold a specification rather than a knob: `4/5` is a written claim that the
  behaviour must hold about 80% of the time.

  The honest caveat, worth remembering before anyone reads too much into it: five
  samples is a small n. Four-of-five does not demonstrate 80% reliability — its
  confidence interval is enormous. This is a flake dampener, not a measurement.

  ## Sequential

  Real provider calls costing real money. A parallel suite that half-fails leaves
  a bill and an unclear picture.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Fixtures
  alias Atelier.Runs
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.TestResult
  alias Atelier.Schema.TestRun
  alias Atelier.Tests
  alias Atelier.Tests.Assertion
  alias Atelier.Tests.Budget
  alias Atelier.Tests.Cassette
  alias Atelier.Tools.Invocation

  @doc """
  Run every tool case — cases that belong to no agent.

  Separate entry point because they belong to no agent, not because they are a
  separate kind of thing: they land in the same tables, with the same result
  shape, and read in the same report.
  """
  @spec run_tool_suite(keyword()) :: {:ok, map()} | {:error, term()}
  def run_tool_suite(opts \\ []) do
    cases = Tests.list_tool_cases()
    started = DateTime.utc_now()
    results = Enum.map(cases, &from_tool/1)

    {:ok, test_run} =
      %TestRun{}
      |> TestRun.changeset(%{
        agent_id: Keyword.get(opts, :agent_id),
        started_at: started,
        finished_at: DateTime.utc_now(),
        total: length(results),
        passed: count(results, "pass"),
        failed: count(results, "fail"),
        skipped: count(results, "not_evaluated") + count(results, "error"),
        required_failed: Enum.count(results, &(&1.outcome in ["fail", "error"] and &1.required))
      })
      |> repo().insert()

    {:ok, Map.put(test_run, :results, Enum.map(results, &store_result(test_run, &1)))}
  end

  @doc """
  Run every active case for an agent against `definition`.

  Returns the `TestRun` with its results preloaded into `:results`. A case whose
  fixture has gone is recorded as `skipped` rather than failed — the case did not
  fail, we failed to run it, and conflating those makes a suite untrustworthy in
  the direction that matters.
  """
  @spec run_suite(String.t(), Definition.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run_suite(agent_id, %Definition{} = definition, opts \\ []) do
    cases = Tests.list(agent_id)
    mode = Keyword.get(opts, :mode, :live)
    estimate = Budget.estimate(cases, mode: mode, model: definition.model["model"])

    # Checked before anything runs. A suite that discovers it is over budget
    # halfway through has already spent the money it was trying not to.
    case Budget.check(estimate) do
      :ok -> do_run_suite(agent_id, definition, cases, estimate, opts)
      {:error, over} -> {:error, {:over_budget, over}}
    end
  end

  defp do_run_suite(agent_id, definition, cases, estimate, opts) do
    {:ok, revision} = Tests.current_revision(agent_id)
    started = DateTime.utc_now()

    results = Enum.map(cases, &evaluate_case(&1, agent_id, definition, opts))

    {:ok, test_run} =
      %TestRun{}
      |> TestRun.changeset(%{
        agent_id: agent_id,
        agent_version_id: Keyword.get(opts, :version_id),
        definition_hash: Definition.content_hash(definition),
        suite_revision_id: revision.id,
        started_at: started,
        finished_at: DateTime.utc_now(),
        total: length(results),
        passed: count(results, "pass"),
        failed: count(results, "fail"),
        skipped: count(results, "not_evaluated") + count(results, "error"),
        required_failed: Enum.count(results, &(&1.outcome in ["fail", "error"] and &1.required))
      })
      |> repo().insert()

    stored = Enum.map(results, &store_result(test_run, &1))

    {:ok, test_run |> Map.put(:results, stored) |> Map.put(:estimate, estimate)}
  end

  defp evaluate_case(%TestCase{} = test_case, agent_id, definition, opts) do
    cond do
      # A tool case calls no model, so cassette mode does not apply to it: there
      # is nothing expensive to avoid, and replaying a recording of a local
      # function call would be testing the recording.
      TestCase.tool?(test_case) -> from_tool(test_case)
      Keyword.get(opts, :mode, :live) == :cassette -> from_cassette(test_case, definition)
      true -> from_provider(test_case, agent_id, definition, opts)
    end
  end

  defp from_tool(%TestCase{} = test_case) do
    run = Invocation.run(test_case)
    assertions = Enum.map(test_case.assertions, &Assertion.evaluate(&1, run))
    passed? = Enum.all?(assertions, &(&1["outcome"] == "pass"))

    %{
      test_case: test_case,
      outcome: if(passed?, do: "pass", else: "fail"),
      samples_run: 1,
      samples_passed: if(passed?, do: 1, else: 0),
      assertion_results: assertions,
      run_ids: [],
      required: TestCase.blocking?(test_case)
    }
  end

  # Cassette mode never falls through to a provider. A run that quietly started
  # spending because a recording was missing would defeat the point of a mode
  # whose whole promise is "this costs nothing and needs no key".
  defp from_cassette(%TestCase{} = test_case, definition) do
    cond do
      not Cassette.playable?(test_case) ->
        not_evaluated(test_case, "no cassette recorded")

      test_case.cassette_pending_review ->
        not_evaluated(
          test_case,
          "cassette is held for review: #{test_case.cassette_pending_detail}"
        )

      Cassette.stale?(test_case, definition.model["model"]) ->
        not_evaluated(test_case, "cassette is stale — re-record it")

      true ->
        run = Cassette.play(test_case)
        assertions = Enum.map(test_case.assertions, &Assertion.evaluate(&1, run))
        passed? = Enum.all?(assertions, &(&1["outcome"] == "pass"))

        %{
          test_case: test_case,
          outcome: if(passed?, do: "pass", else: "fail"),
          samples_run: 1,
          samples_passed: if(passed?, do: 1, else: 0),
          assertion_results: assertions,
          run_ids: [],
          required: TestCase.blocking?(test_case)
        }
    end
  end

  defp not_evaluated(test_case, reason) do
    %{
      test_case: test_case,
      outcome: "not_evaluated",
      samples_run: 0,
      samples_passed: 0,
      assertion_results: [
        %{"tier" => "cassette", "kind" => "playback", "outcome" => "error", "detail" => reason}
      ],
      run_ids: [],
      required: TestCase.blocking?(test_case)
    }
  end

  defp from_provider(%TestCase{} = test_case, agent_id, definition, opts) do
    case fixture_for(test_case) do
      nil ->
        %{
          test_case: test_case,
          outcome: "not_evaluated",
          samples_run: 0,
          samples_passed: 0,
          assertion_results: [],
          run_ids: [],
          required: TestCase.blocking?(test_case)
        }

      fixture ->
        samples =
          Enum.map(1..test_case.samples//1, fn _n ->
            sample(agent_id, definition, fixture, test_case, opts)
          end)

        passed = Enum.count(samples, & &1.passed?)

        %{
          test_case: test_case,
          outcome: if(passed >= test_case.pass_threshold, do: "pass", else: "fail"),
          samples_run: length(samples),
          samples_passed: passed,
          # The last sample's assertion detail. With N samples there are N sets;
          # showing the most recent keeps the failure concrete, and the counts
          # above carry the spread.
          assertion_results: samples |> List.last() |> Map.get(:assertions, []),
          run_ids: Enum.map(samples, & &1.run_id) |> Enum.reject(&is_nil/1),
          required: TestCase.blocking?(test_case)
        }
    end
  end

  defp sample(agent_id, definition, fixture, test_case, opts) do
    # The case decides how much of the agent runs. A stubbed case answers every
    # tool call from its own stubs and is deterministic enough for CI; an
    # integration case executes them and is the only thing that proves the tool.
    # This is a property of the case, not of the invocation, so a suite run
    # cannot silently promote one class into the other.
    run_opts =
      opts
      |> Keyword.take([:version_id, :model])
      |> Keyword.put(:mode, TestCase.run_mode(test_case))
      |> Keyword.put(:tool_stubs, test_case.tool_stubs || %{})

    case Runs.run(agent_id, definition, fixture, run_opts) do
      {:ok, run} ->
        assertions = Enum.map(test_case.assertions, &Assertion.evaluate(&1, run))

        # An assertion that could not be evaluated does not pass. Reporting it as
        # a pass would be a green tick nobody earned.
        %{
          passed?: Enum.all?(assertions, &(&1["outcome"] == "pass")),
          assertions: assertions,
          run_id: run.id
        }

      {:error, _reason} ->
        %{passed?: false, assertions: [], run_id: nil}
    end
  end

  defp fixture_for(%TestCase{fixture_id: nil}), do: nil
  defp fixture_for(%TestCase{fixture_id: id}), do: Fixtures.get(id)

  defp store_result(test_run, result) do
    {:ok, stored} =
      %TestResult{}
      |> TestResult.changeset(%{
        test_run_id: test_run.id,
        test_case_id: result.test_case.id,
        outcome: result.outcome,
        samples_run: result.samples_run,
        samples_passed: result.samples_passed,
        assertion_results: result.assertion_results,
        run_ids: result.run_ids,
        required: result.required
      })
      |> repo().insert()

    stored
  end

  defp count(results, outcome), do: Enum.count(results, &(&1.outcome == outcome))

  defp repo, do: Config.repo!()
end

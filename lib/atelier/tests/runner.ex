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

  require Logger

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
  alias Atelier.Subject
  alias Atelier.Tools.Invocation

  @doc """
  Run tool cases — every one in the catalog, or one tool's.

  Separate entry point because they belong to no agent, not because they are a
  separate kind of thing: they land in the same tables, with the same result
  shape, and read in the same report.

  Options: `:tool_name` to run one tool's cases; `:case_ids` to run a selection
  of those, which is recorded as partial.
  """
  @spec run_tool_suite(keyword()) :: {:ok, map()} | {:error, term()}
  def run_tool_suite(opts \\ []) do
    tool_name = Keyword.get(opts, :tool_name)
    population = Tests.list_tool_cases(tool_name)
    cases = select(population, Keyword.get(opts, :case_ids))
    started = DateTime.utc_now()
    results = Enum.map(cases, &from_tool/1)

    columns = if tool_name, do: %{subject: "tool", tool_name: tool_name}, else: %{subject: "tool"}

    {:ok, test_run} =
      %TestRun{}
      |> TestRun.changeset(
        columns
        |> Map.merge(Atelier.Runs.target_attrs(opts))
        |> Map.merge(%{
          agent_id: Keyword.get(opts, :agent_id),
          started_at: started,
          finished_at: DateTime.utc_now(),
          selection: Enum.map(cases, & &1.id),
          partial: partial?(population, cases)
        })
        |> Map.merge(tally(results))
      )
      |> repo().insert()

    {:ok, Map.put(test_run, :results, Enum.map(results, &store_result(test_run, &1)))}
  end

  @doc """
  Run the active cases for a subject against `definition`.

  The first argument is an `Atelier.Subject`, or an agent id. `:case_ids`
  narrows the run to a selection, and the result is then recorded as partial:
  useful while iterating, and never evidence for a publish.

  Returns the `TestRun` with its results preloaded into `:results`. A case whose
  fixture has gone is recorded as `skipped` rather than failed — the case did not
  fail, we failed to run it, and conflating those makes a suite untrustworthy in
  the direction that matters.
  """
  @spec run_suite(Subject.t() | String.t(), Definition.t() | term(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def run_suite(subject_or_id, definition, opts \\ [])

  # A tool's suite runs against its contract, which is not a definition and
  # costs nothing to run, so it takes the tool path with the selection kept.
  def run_suite(%Subject{kind: :tool, id: tool_name}, _contract, opts) do
    run_tool_suite(Keyword.put(opts, :tool_name, tool_name))
  end

  def run_suite(subject_or_id, definition, opts) do
    subject = Subject.from(subject_or_id)
    population = Tests.list(subject)
    cases = select(population, Keyword.get(opts, :case_ids))
    mode = Keyword.get(opts, :mode, :live)
    estimate = Budget.estimate(cases, mode: mode, model: model_of(definition))

    # Checked before anything runs. A suite that discovers it is over budget
    # halfway through has already spent the money it was trying not to.
    case Budget.check(estimate) do
      :ok -> do_run_suite(subject, definition, population, cases, estimate, opts)
      {:error, over} -> {:error, {:over_budget, over}}
    end
  end

  defp do_run_suite(subject, definition, population, cases, estimate, opts) do
    # A revision identifies a case set for a publish gate, which tools do not
    # have: a tool ships when its code ships.
    revision_id =
      case subject.kind do
        :tool ->
          nil

        _ ->
          case Tests.current_revision(subject) do
            {:ok, revision} ->
              revision.id

            # A revision names a case set so a publish gate can say which one it
            # checked. Failing to mint one is worth a log and a run without it,
            # not an error tuple cast into a `binary_id` column — which is what
            # `with/1` quietly did here, so the whole suite run failed to insert
            # and the reason was three layers away from the cause.
            {:error, reason} ->
              Logger.warning(
                "[atelier] no suite revision for #{inspect(subject)}: " <>
                  inspect(reason)
              )

              nil
          end
      end

    started = DateTime.utc_now()

    results = Enum.map(cases, &evaluate_case(&1, subject, definition, opts))

    {:ok, test_run} =
      %TestRun{}
      |> TestRun.changeset(
        subject
        |> Subject.columns()
        |> Map.merge(Atelier.Runs.target_attrs(opts))
        |> Map.merge(%{
          agent_version_id: Keyword.get(opts, :version_id),
          definition_hash: hash_of(definition),
          suite_revision_id: revision_id,
          started_at: started,
          finished_at: DateTime.utc_now(),
          selection: Enum.map(cases, & &1.id),
          partial: partial?(population, cases)
        })
        |> Map.merge(tally(results))
      )
      |> repo().insert()

    stored = Enum.map(results, &store_result(test_run, &1))

    {:ok, test_run |> Map.put(:results, stored) |> Map.put(:estimate, estimate)}
  end

  # A selection of everything is not partial. What makes a run partial is that
  # a case which could have run did not.
  defp select(population, nil), do: population

  defp select(population, ids) when is_list(ids) do
    wanted = MapSet.new(ids)
    Enum.filter(population, &MapSet.member?(wanted, &1.id))
  end

  defp partial?(population, cases), do: length(cases) < length(population)

  defp tally(results) do
    %{
      total: length(results),
      passed: count(results, "pass"),
      failed: count(results, "fail"),
      skipped: count(results, "not_evaluated") + count(results, "error"),
      required_failed: Enum.count(results, &(&1.outcome in ["fail", "error"] and &1.required))
    }
  end

  defp evaluate_case(%TestCase{} = test_case, subject, definition, opts) do
    cond do
      # A tool case calls no model, so cassette mode does not apply to it: there
      # is nothing expensive to avoid, and replaying a recording of a local
      # function call would be testing the recording.
      TestCase.tool?(test_case) -> from_tool(test_case)
      Keyword.get(opts, :mode, :live) == :cassette -> from_cassette(test_case, definition)
      true -> from_provider(test_case, subject, definition, opts)
    end
  end

  # A chain is run by its version, an agent by its definition; the suite does
  # not care which, but the hash and the model live in different places.
  defp hash_of(%Definition{} = definition), do: Definition.content_hash(definition)
  defp hash_of(%{content_hash: hash}), do: hash
  defp hash_of(_other), do: nil

  defp model_of(%Definition{model: model}), do: model["model"]
  defp model_of(_other), do: nil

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
      run_ids: if(run.id, do: [run.id], else: []),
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

      Cassette.stale?(test_case, model_of(definition)) ->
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

  defp from_provider(%TestCase{} = test_case, subject, definition, opts) do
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
            sample(subject, definition, fixture, test_case, opts)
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

  defp sample(subject, definition, fixture, test_case, opts) do
    # The case decides how much of the agent runs. A stubbed case answers every
    # tool call from its own stubs and is deterministic enough for CI; an
    # integration case executes them and is the only thing that proves the tool.
    # This is a property of the case, not of the invocation, so a suite run
    # cannot silently promote one class into the other.
    run_opts =
      opts
      |> Keyword.take([:version_id, :model, :target, :actor])
      |> Keyword.put(:mode, TestCase.run_mode(test_case))
      |> Keyword.put(:tool_stubs, test_case.tool_stubs || %{})

    case run_sample(subject, definition, fixture, run_opts) do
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

  # A composition's case runs the whole arrangement, approving its gates as it
  # goes: the suite is the person who would have approved, and a suite that parked
  # at a gate would never report.
  #
  # Two things this got wrong, both of which meant it could never have run:
  #
  #   * `Engine.run/3` takes the state a run starts with, not a `%Fixture{}` —
  #     handing it the struct died in `State.new/1` on `Map.new` over a struct;
  #   * `approve: true` was passed as though the engine knew it. It does not, and
  #     should not: approving is per node and needs an actor. A suite run has to
  #     open the gates itself, which is what a test run *is* — nobody is there to
  #     click, and a case that stopped at the first gate would assert nothing
  #     about everything after it.
  defp run_sample(%Subject{kind: :composition}, version, fixture, run_opts) do
    actor = Keyword.get(run_opts, :actor) || Atelier.Actor.system()

    with {:ok, run} <- Atelier.Engine.run(version, input_of(fixture), run_opts) do
      open_gates(run, actor)
    end
  end

  defp run_sample(subject, definition, fixture, run_opts),
    do: Runs.run(subject, definition, fixture, run_opts)

  # A fixture's input is the state; a case with no fixture starts from nothing.
  defp input_of(%Atelier.Schema.Fixture{input: input}) when is_map(input), do: input
  defp input_of(input) when is_map(input), do: input
  defp input_of(_other), do: %{}

  # Every gate, in turn, until the run is no longer waiting on one. A loop rather
  # than one approval because approving one gate never opens another — which is
  # the whole point of per-node approval, and the bug the chain runner had.
  defp open_gates(%{status: "gated"} = run, actor) do
    case Atelier.Engine.gated_node(run) do
      nil ->
        {:ok, run}

      node ->
        with {:ok, approved} <- Atelier.Engine.approve(run, node, actor),
             {:ok, driven} <- Atelier.Engine.drive(approved) do
          open_gates(driven, actor)
        end
    end
  end

  defp open_gates(run, _actor), do: {:ok, run}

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

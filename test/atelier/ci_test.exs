defmodule Atelier.CITest do
  @moduledoc """
  What makes the regression library survive contact with CI: cassettes, a budget
  that fails rather than drops, and bundles whose bytes only move when their
  content does.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed

  setup do
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    agent = Atelier.agent(Seed.conversation_key())
    definition = Atelier.published_definition(agent.key)

    {:ok, fixture} =
      Atelier.create_fixture(
        %{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        },
        Atelier.Test.author()
      )

    {:ok, test_case} =
      Atelier.create_test_case(
        %{
          agent_id: agent.id,
          name: "mentions the stub",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "stub"}}
          ]
        },
        Atelier.Test.author()
      )

    %{agent: agent, definition: definition, fixture: fixture, test_case: test_case}
  end

  describe "cassettes" do
    test "a recorded case runs with no provider call at all", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)
      {:ok, _} = Atelier.record_cassette(test_case, run, Atelier.Test.author())

      # Make any provider call impossible. Cassette mode must not need one.
      Atelier.Test.install_stub_runtime(runnable: false)

      {:ok, test_run} = Atelier.run_suite(agent.id, definition, mode: :cassette)

      assert test_run.passed == 1
      assert test_run.failed == 0
      [result] = test_run.results
      assert result.run_ids == []
    end

    test "a case with no cassette is not evaluated, never quietly passed", %{
      agent: agent,
      definition: definition
    } do
      {:ok, test_run} = Atelier.run_suite(agent.id, definition, mode: :cassette)

      assert test_run.skipped == 1
      assert test_run.passed == 0

      [result] = test_run.results
      assert result.outcome == "not_evaluated"
      assert [%{"detail" => "no cassette recorded"}] = result.assertion_results
    end

    test "a stale cassette is not evaluated rather than trusted", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, run, Atelier.Test.author())

      # Recorded a while ago, under the default weekly cadence.
      {:ok, _} =
        Atelier.update_test_case(
          recorded,
          %{
            cassette_recorded_at: DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)
          },
          Atelier.Test.author()
        )

      {:ok, test_run} = Atelier.run_suite(agent.id, definition, mode: :cassette)

      assert test_run.skipped == 1
      assert [%{assertion_results: [%{"detail" => detail}]}] = test_run.results
      assert detail =~ "stale"
    end

    test "a model change invalidates immediately, regardless of cadence", %{
      test_case: test_case,
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, run, Atelier.Test.author())

      refute Atelier.cassette_stale?(recorded, definition.model["model"])
      # Cadence is about drift behind a stable model id; a different model is not
      # drift, it is a different thing.
      assert Atelier.cassette_stale?(recorded, "some-other-model")
    end

    test "a re-record that changes an outcome is held for review, not accepted", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, first, Atelier.Test.author())

      # The model now says something that fails the assertion.
      Atelier.Test.install_stub_runtime(content: "an entirely different answer")
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      assert {:review, flagged, shift} =
               Atelier.record_cassette(recorded, second, Atelier.Test.author())

      assert flagged.cassette_pending_review
      assert shift.detail =~ "pass → fail"
      # The old recording is still there — nothing was absorbed silently.
      assert flagged.cassette == recorded.cassette
    end

    test "and a held case is not evaluated until somebody looks", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, first, Atelier.Test.author())
      Atelier.Test.install_stub_runtime(content: "different")
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      {:review, _flagged, _shift} =
        Atelier.record_cassette(recorded, second, Atelier.Test.author())

      {:ok, test_run} = Atelier.run_suite(agent.id, definition, mode: :cassette)

      assert test_run.skipped == 1
      assert [%{assertion_results: [%{"detail" => detail}]}] = test_run.results
      assert detail =~ "held for review"
    end

    test "approving a held re-record replaces the cassette deliberately", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, first, Atelier.Test.author())
      Atelier.Test.install_stub_runtime(content: "different")
      {:ok, second} = Atelier.run(agent.id, definition, fixture)
      {:review, flagged, _} = Atelier.record_cassette(recorded, second, Atelier.Test.author())

      {:ok, approved} = Atelier.approve_cassette(flagged, second, Atelier.Test.author())

      refute approved.cassette_pending_review
      assert approved.cassette["response"]["content"] == "different"
    end

    test "a re-record that changes nothing replaces quietly", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, recorded} = Atelier.record_cassette(test_case, first, Atelier.Test.author())
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      assert {:ok, updated} = Atelier.record_cassette(recorded, second, Atelier.Test.author())
      refute updated.cassette_pending_review
    end
  end

  describe "budget" do
    test "a case with a fresh cassette costs nothing", %{
      agent: agent,
      definition: definition,
      test_case: test_case,
      fixture: fixture
    } do
      before = Atelier.suite_estimate(Atelier.test_cases(agent.id), mode: :cassette)
      assert before.paid_cases == 1

      {:ok, run} = Atelier.run(agent.id, definition, fixture)
      {:ok, _} = Atelier.record_cassette(test_case, run, Atelier.Test.author())

      after_recording =
        Atelier.suite_estimate(Atelier.test_cases(agent.id), mode: :cassette)

      assert after_recording.free_cases == 1
      assert after_recording.estimated_cost == 0.0
    end

    test "an over-budget suite fails rather than running a subset", %{
      agent: agent,
      definition: definition
    } do
      previous = Application.get_env(:atelier, :budget_cap)
      on_exit(fn -> Application.put_env(:atelier, :budget_cap, previous) end)
      Application.put_env(:atelier, :budget_cap, 0.0000001)

      assert {:error, {:over_budget, over}} =
               Atelier.run_suite(agent.id, definition, mode: :live)

      explanation = Atelier.explain_budget(over)
      assert explanation =~ "over the cap"
      assert explanation =~ "Cheapest ways to fit"
      assert explanation =~ "record cassettes"
    end

    test "uncapped by default, so the first weeks measure rather than guess", %{agent: agent} do
      assert Atelier.config(:budget_cap) == nil

      assert Atelier.within_budget?(Atelier.suite_estimate(Atelier.test_cases(agent.id))) == :ok
    end
  end

  describe "bundles" do
    test "are byte-identical when nothing changed", %{definition: definition} do
      at = "2026-01-01T00:00:00Z"

      first = Atelier.bundle([definition], environment: "test", frozen_at: at)
      second = Atelier.bundle([definition], environment: "test", frozen_at: at)

      assert first == second
    end

    test "sort keys, so map ordering cannot move the bytes", %{definition: definition} do
      {:ok, decoded} = definition |> List.wrap() |> Atelier.bundle() |> Atelier.decode_export()

      assert Map.keys(decoded) == Enum.sort(Map.keys(decoded))
    end

    test "ignore the header when comparing, so re-taking one is not a change", %{
      definition: definition
    } do
      earlier = Atelier.bundle([definition], frozen_at: "2026-01-01T00:00:00Z")
      later = Atelier.bundle([definition], frozen_at: "2026-06-01T00:00:00Z")

      refute earlier == later
      refute Atelier.export_changed?(earlier, later)
    end

    test "notice a real change", %{definition: definition} do
      before = Atelier.bundle([definition])
      after_change = Atelier.bundle([%{definition | system_prompt: "different"}])

      assert Atelier.export_changed?(before, after_change)
    end

    test "carry test cases without local bookkeeping", %{agent: agent} do
      {:ok, decoded} = Atelier.export_bundle(cases: true) |> Atelier.decode_export()

      exported = Enum.find(decoded["cases"], &(&1["name"] == "mentions the stub"))

      # A case means the same thing in another database; a row id would make it
      # mean "this row here".
      assert exported
      assert exported["agent_key"] == agent.key
      refute Map.has_key?(exported, "id")
      refute Map.has_key?(exported, "agent_id")
      refute Map.has_key?(exported, "fixture_id")
    end
  end
end

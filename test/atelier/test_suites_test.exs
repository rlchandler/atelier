defmodule Atelier.TestSuitesTest do
  @moduledoc """
  The regression library end to end: promote a run into a case, run the suite,
  and let a flapping case take itself out of the blocking path.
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
          input: %{"messages" => [%{"role" => "user", "content" => "how do I deploy?"}]}
        },
        Atelier.Test.author()
      )

    %{agent: agent, definition: definition, fixture: fixture}
  end

  defp contains_case(agent, fixture, text, opts \\ []) do
    Atelier.create_test_case(
      Enum.into(opts, %{
        agent_id: agent.id,
        name: Keyword.get(opts, :name, "says #{text}"),
        fixture_id: fixture.id,
        assertions: [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => text}}]
      }),
      Atelier.Test.author()
    )
  end

  describe "authoring" do
    test "a case needs at least one assertion", %{agent: agent, fixture: fixture} do
      assert {:error, changeset} =
               Atelier.create_test_case(
                 %{
                   agent_id: agent.id,
                   name: "empty",
                   fixture_id: fixture.id,
                   assertions: []
                 },
                 Atelier.Test.author()
               )

      assert "a case needs at least one assertion" in errors_on(changeset).assertions
    end

    test "an unevaluatable assertion is rejected at authoring", %{agent: agent, fixture: fixture} do
      assert {:error, changeset} =
               Atelier.create_test_case(
                 %{
                   agent_id: agent.id,
                   name: "nonsense",
                   fixture_id: fixture.id,
                   assertions: [%{"tier" => "vibes", "kind" => "good"}]
                 },
                 Atelier.Test.author()
               )

      assert Enum.any?(errors_on(changeset).assertions, &(&1 =~ "unknown_tier"))
    end

    test "a threshold above the sample count is refused", %{agent: agent, fixture: fixture} do
      assert {:error, changeset} =
               contains_case(agent, fixture, "x", samples: 3, pass_threshold: 5)

      assert "cannot exceed samples (3)" in errors_on(changeset).pass_threshold
    end

    test "a run can be promoted into a case", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      {:ok, test_case} =
        Atelier.promote_run(
          run,
          %{
            name: "from a run I just did",
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert test_case.origin == "promoted"
      assert test_case.fixture_id == fixture.id
      assert test_case.agent_id == agent.id
    end
  end

  describe "running a suite" do
    test "records a result per case with the assertion detail", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, _} = contains_case(agent, fixture, "stub", name: "passes")
      {:ok, _} = contains_case(agent, fixture, "absent", name: "fails")

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.total == 2
      assert test_run.passed == 1
      assert test_run.failed == 1

      failing = Enum.find(test_run.results, &(&1.outcome == "fail"))
      assert [%{"detail" => detail}] = failing.assertion_results
      assert detail =~ "did not contain"
    end

    test "a required failure blocks a publish; an advisory one does not", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, _} = contains_case(agent, fixture, "absent", name: "advisory")
      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.failed == 1
      assert test_run.required_failed == 0
      assert Atelier.suite_publishable?(test_run)

      {:ok, _} = contains_case(agent, fixture, "absent", name: "required", required: true)
      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.required_failed == 1
      refute Atelier.suite_publishable?(test_run)
    end

    test "samples are run and counted, and the threshold decides", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, _} = contains_case(agent, fixture, "stub", samples: 3, pass_threshold: 2)

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      [result] = test_run.results
      assert result.samples_run == 3
      assert result.samples_passed == 3
      assert result.outcome == "pass"
    end

    test "a case whose fixture is gone is skipped, not failed", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(agent, fixture, "stub")
      {:ok, _} = Atelier.update_test_case(test_case, %{fixture_id: nil}, Atelier.Test.author())

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      # The case did not fail; we failed to run it. Conflating those makes a
      # suite untrustworthy in the direction that matters.
      assert test_run.skipped == 1
      assert test_run.failed == 0
    end

    test "links each result back to the runs that produced it", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, _} = contains_case(agent, fixture, "stub")
      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      [result] = test_run.results
      assert [run_id] = result.run_ids
      assert Atelier.run(run_id)
    end

    test "retired cases do not run", %{agent: agent, definition: definition, fixture: fixture} do
      {:ok, test_case} = contains_case(agent, fixture, "stub")
      {:ok, _} = Atelier.retire_test_case(test_case, "superseded", Atelier.Test.author())

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.total == 0
    end
  end

  describe "suite revisions" do
    test "identify a case set, and are reused when it has not changed", %{
      agent: agent,
      fixture: fixture
    } do
      {:ok, _} = contains_case(agent, fixture, "a", name: "a")
      {:ok, first} = Atelier.suite_revision(agent.id)
      {:ok, again} = Atelier.suite_revision(agent.id)

      assert first.id == again.id

      {:ok, _} = contains_case(agent, fixture, "b", name: "b")
      {:ok, third} = Atelier.suite_revision(agent.id)

      assert third.revision == first.revision + 1
      refute third.content_hash == first.content_hash
    end
  end

  describe "the onboarding cases that make D3 safe" do
    test "every onboarding step-agent arrives with a required schema case" do
      keys = Enum.filter(Seed.agent_keys(), &String.starts_with?(&1, "onboarding:"))

      assert keys != []

      for key <- keys do
        agent = Atelier.agent(key)
        [test_case] = Atelier.test_cases(agent.id)

        # Onboarding step-agents are fully editable. What protects the flow is
        # not read-only status, it is a required case that blocks a publish when
        # the structured-output shape breaks.
        assert test_case.required
        assert test_case.status == "active"

        kinds = Enum.map(test_case.assertions, & &1["kind"])
        assert "matches_output_schema" in kinds
        assert "no_error" in kinds
      end
    end

    test "importing twice does not duplicate them" do
      counts = fn ->
        for key <- Seed.agent_keys(),
            agent = Atelier.agent(key),
            do: length(Atelier.test_cases(agent.id))
      end

      before = counts.()

      Seed.seed()

      assert counts.() == before
    end

    test "the case fails when an agent stops returning the schema" do
      key = Seed.onboarding_key("user_base_analysis")
      agent = Atelier.agent(key)
      definition = Atelier.published_definition(key)

      # The stub answers prose rather than the structured shape — which is what a
      # broken prompt edit looks like from the outside.
      Atelier.Test.install_stub_runtime(content: "Sure! Where are your users based?")
      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.required_failed == 1
      refute Atelier.suite_publishable?(test_run)
    end

    test "and passes when it does" do
      key = Seed.onboarding_key("user_base_analysis")
      agent = Atelier.agent(key)
      definition = Atelier.published_definition(key)

      Atelier.Test.install_stub_runtime(
        content: ~s({"reply":"Got it.","provided":true,"value":"US and western Europe"})
      )

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.required_failed == 0
      assert Atelier.suite_publishable?(test_run)
    end
  end

  describe "quarantine" do
    test "demotes a case that flips across runs of the same definition", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(agent, fixture, "alpha", required: true)

      # Flip the stub's answer between runs, same definition throughout.
      for content <- ["alpha", "beta", "alpha", "beta"] do
        Atelier.Test.install_stub_runtime(content: content)
        {:ok, _} = Atelier.run_suite(agent.id, definition)
      end

      assert Atelier.flapping?(Atelier.test_case(test_case.id))

      %{quarantined: quarantined} = Atelier.sweep_quarantine(agent.id)

      assert test_case.name in quarantined

      demoted = Atelier.test_case(test_case.id)
      assert demoted.status == "quarantined"
      refute demoted.required
      assert demoted.quarantine_reason =~ "flipped outcome"
    end

    test "leaves a consistently failing case alone — that is a real problem", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(agent, fixture, "never appears", required: true)

      for _ <- 1..4, do: {:ok, _} = Atelier.run_suite(agent.id, definition)

      refute Atelier.flapping?(Atelier.test_case(test_case.id))
      assert Atelier.sweep_quarantine(agent.id).quarantined == []
      assert Atelier.test_case(test_case.id).required
    end

    test "a quarantined case keeps running — quarantine is not muting", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(agent, fixture, "stub")

      {:ok, _} =
        Atelier.update_test_case(
          test_case,
          %{
            status: "quarantined",
            quarantined_at: DateTime.utc_now()
          },
          Atelier.Test.author()
        )

      {:ok, test_run} = Atelier.run_suite(agent.id, definition)

      assert test_run.total == 1
      assert test_run.passed == 1
      assert test_run.required_failed == 0
    end

    test "a released case blocks again", %{agent: agent, fixture: fixture} do
      {:ok, test_case} = contains_case(agent, fixture, "stub")

      {:ok, quarantined} =
        Atelier.update_test_case(test_case, %{status: "quarantined"}, Atelier.Test.author())

      {:ok, released} = Atelier.release_from_quarantine(quarantined, Atelier.Test.author())

      assert released.status == "active"
      assert released.quarantine_reason == nil
    end

    test "the flip threshold is configuration, not a constant", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(agent, fixture, "alpha")

      for content <- ["alpha", "beta"] do
        Atelier.Test.install_stub_runtime(content: content)
        {:ok, _} = Atelier.run_suite(agent.id, definition)
      end

      # Two runs, one flip: not flapping at the default of 3, flapping at 1.
      refute Atelier.flapping?(Atelier.test_case(test_case.id), 3)
      assert Atelier.flapping?(Atelier.test_case(test_case.id), 1)
    end
  end

  describe "stubbed and integration are classes, not outcomes" do
    setup do
      agent = Atelier.agent(Seed.conversation_key())
      %{agent: agent}
    end

    test "a case defaults to stubbed, which runs no tool", %{agent: agent} do
      {:ok, test_case} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "asks nicely",
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert test_case.test_class == "stubbed"
      assert Atelier.case_run_mode(test_case) == :stubbed
      refute Atelier.integration_case?(test_case)
    end

    test "an unrecognised class reads as stubbed", %{agent: agent} do
      # The safe reading of a value nobody recognises is the one that runs
      # nothing.
      {:ok, test_case} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "from the future",
            test_class: "something_new",
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert Atelier.case_run_mode(test_case) == :stubbed
    end

    test "the two populations are countable separately", %{agent: agent} do
      for {name, class} <- [{"a", "stubbed"}, {"b", "integration"}, {"c", "stubbed"}] do
        {:ok, _} =
          Atelier.create_test_case(
            %{
              agent_id: agent.id,
              name: name,
              test_class: class,
              assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
            },
            Atelier.Test.author()
          )
      end

      # "15 passed" hides which of them proved anything.
      assert length(Atelier.test_cases_by_class(agent.id, :stubbed)) == 2
      assert length(Atelier.test_cases_by_class(agent.id, :integration)) == 1
    end

    test "required means required *stubbed*", %{agent: agent} do
      # CI cannot execute run_opentofu, so a required integration case would make
      # publishing depend on something CI cannot do — the gate would either block
      # forever or be quietly bypassed.
      {:ok, _} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "needs real tools",
            required: true,
            test_class: "integration",
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert Atelier.blocking_cases(agent.id) == []

      {:ok, _} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "needs nothing real",
            required: true,
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert [%{name: "needs nothing real"}] = Atelier.blocking_cases(agent.id)
    end
  end

  describe "assertions over a whole execution" do
    defp run_with(interactions, final \\ %{}) do
      Atelier.Test.run_stub(response: final, interactions: interactions)
    end

    test "a tool called on a later turn counts as called" do
      # It used to read `run.response`, which is one turn. An agent that called
      # run_infracost on turn two looked exactly like one that never called it.
      run =
        run_with([
          %{"response" => %{"content" => "let me look"}, "tool_calls" => []},
          %{"response" => %{"content" => "ok"}, "tool_calls" => [%{"name" => "run_infracost"}]}
        ])

      assertion = %{
        "tier" => "structural",
        "kind" => "tool_called",
        "config" => %{"name" => "run_infracost"}
      }

      assert %{"outcome" => "pass"} = Atelier.evaluate_assertion(assertion, run)
    end

    test "and a tool never called still fails" do
      run = run_with([%{"response" => %{"content" => "no"}, "tool_calls" => []}])

      assertion = %{
        "tier" => "structural",
        "kind" => "tool_called",
        "config" => %{"name" => "run_infracost"}
      }

      assert %{"outcome" => "fail", "detail" => detail} =
               Atelier.evaluate_assertion(assertion, run)

      assert detail =~ "no tools"
    end

    test "turn count can be bounded" do
      # A prompt change that sends an agent round the loop three more times has
      # changed its cost and its latency even when the answer is the same.
      run = run_with(Enum.map(1..4, fn n -> %{"response" => %{"content" => "#{n}"}} end))

      over = %{"tier" => "structural", "kind" => "turns_at_most", "config" => %{"count" => 2}}
      under = %{"tier" => "structural", "kind" => "turns_at_most", "config" => %{"count" => 6}}

      assert %{"outcome" => "fail", "detail" => detail} =
               Atelier.evaluate_assertion(over, run)

      assert detail =~ "more than the 2"
      assert %{"outcome" => "pass"} = Atelier.evaluate_assertion(under, run)
    end

    test "textual assertions read the final message, not every turn" do
      # "contains" against four turns would be ambiguous — contains where?
      run =
        run_with(
          [
            %{"response" => %{"content" => "thinking about widgets"}},
            %{"response" => %{"content" => "the answer is 42"}}
          ],
          %{"content" => "the answer is 42"}
        )

      contains = %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "42"}}
      earlier = %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "widgets"}}

      assert %{"outcome" => "pass"} = Atelier.evaluate_assertion(contains, run)
      assert %{"outcome" => "fail"} = Atelier.evaluate_assertion(earlier, run)
    end

    test "a run recorded before executions existed still evaluates" do
      # Every run written before this milestone has no execution, and a suite
      # that started erroring on its own history would be worse than one that
      # covers less.
      run =
        Atelier.Test.run_stub(
          response: %{"content" => "hi", "tool_calls" => [%{"name" => "code_scan"}]}
        )

      assertion = %{
        "tier" => "structural",
        "kind" => "tool_called",
        "config" => %{"name" => "code_scan"}
      }

      assert %{"outcome" => "pass"} = Atelier.evaluate_assertion(assertion, run)
    end
  end
end

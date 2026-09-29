defmodule Atelier.SubjectsTest do
  @moduledoc """
  T0 of the testing plan: fixtures, cases, runs, and suite runs know what they
  are about, a run records what it ran against, and a selection of cases is a
  partial run that can never stand as publish evidence.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed
  alias Atelier.Subject

  @author Atelier.actor("ryan", name: "Ryan", permissions: [:view, :draft, :approve, :publish])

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

  defp contains_case(subject, fixture, text, opts \\ []) do
    Atelier.create_test_case(
      subject,
      Enum.into(opts, %{
        name: Keyword.get(opts, :name, "says #{text}"),
        fixture_id: fixture.id,
        assertions: [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => text}}]
      }),
      Atelier.Test.author()
    )
  end

  describe "subjects" do
    test "everything written before subjects existed reads as an agent row", %{
      agent: agent,
      fixture: fixture
    } do
      assert fixture.subject == "agent"
      assert Subject.of(fixture) == Subject.agent(agent.id)
      assert Subject.same?(Subject.of(fixture), Subject.agent(agent))
    end

    test "an agent id still works everywhere a subject does", %{agent: agent, fixture: fixture} do
      assert Enum.map(Atelier.fixtures(agent.id), & &1.id) ==
               Enum.map(Atelier.fixtures(Subject.agent(agent)), & &1.id)

      assert fixture.id in Enum.map(Atelier.fixtures(agent.id), & &1.id)
    end

    test "a tool fixture carries arguments rather than messages" do
      assert {:error, changeset} =
               Atelier.create_fixture(
                 Subject.tool("run_infracost"),
                 %{
                   name: "no args",
                   input: %{"messages" => [%{"role" => "user", "content" => "hi"}]}
                 },
                 Atelier.Test.author()
               )

      assert "must contain the tool's arguments" in errors_on(changeset).input

      assert {:ok, fixture} =
               Atelier.create_fixture(
                 Subject.tool("run_infracost"),
                 %{
                   name: "a path",
                   input: %{"arguments" => %{"path" => "/tmp/x"}}
                 },
                 Atelier.Test.author()
               )

      assert fixture.subject == "tool"
      assert fixture.tool_name == "run_infracost"
      assert Atelier.fixtures(Subject.tool("run_infracost")) |> Enum.map(& &1.id) == [fixture.id]
      assert Atelier.fixtures(Subject.tool("other_tool")) == []
    end

    test "names are unique per subject, not across them", %{agent: agent, fixture: fixture} do
      assert {:ok, _} =
               Atelier.create_fixture(
                 Subject.tool("run_infracost"),
                 %{
                   name: fixture.name,
                   input: %{"arguments" => %{}}
                 },
                 Atelier.Test.author()
               )

      assert {:error, changeset} =
               Atelier.create_fixture(
                 Subject.agent(agent),
                 %{
                   name: fixture.name,
                   input: %{"messages" => [%{"role" => "user", "content" => "again"}]}
                 },
                 Atelier.Test.author()
               )

      assert errors_on(changeset)[:name] || errors_on(changeset)[:agent_id]
    end
  end

  describe "runs are scoped by subject and record their target" do
    test "sequence numbers count per subject", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, agent_run} = Atelier.run(agent.id, definition, fixture)
      {:ok, tool_run} = Atelier.run(Subject.tool("run_infracost"), definition, fixture)

      assert agent_run.seq == 1
      assert tool_run.seq == 1
      assert tool_run.subject == "tool"
      assert tool_run.tool_name == "run_infracost"
      assert is_nil(tool_run.agent_id)

      assert Enum.map(Atelier.runs(Subject.tool("run_infracost")), & &1.id) == [tool_run.id]
      assert Enum.map(Atelier.runs(agent.id), & &1.id) == [agent_run.id]
    end

    test "the target is what a reader would call it", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture, target: {:version, 1})

      assert run.target_kind == "version"
      assert run.target_ref == "1"
      assert Enum.map(Atelier.runs(agent.id, target: {:version, 1}), & &1.id) == [run.id]
      assert Atelier.runs(agent.id, target: {:draft, "nope"}) == []
    end

    test "the mode is recorded on the run", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, replay} = Atelier.run(agent.id, definition, fixture)
      {:ok, stubbed} = Atelier.run(agent.id, definition, fixture, mode: :stubbed)

      assert replay.mode == "replay"
      assert stubbed.mode == "stubbed"
    end

    test "a promoted run keeps its class", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture, mode: :replay)

      {:ok, test_case} =
        Atelier.promote_run(
          run,
          %{
            name: "from a replay",
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      assert test_case.test_class == "replay"
      assert Atelier.case_run_mode(test_case) == :replay
      assert test_case.agent_id == agent.id
    end
  end

  describe "a selection is a partial run" do
    test "runs only the chosen cases and says so", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, one} = contains_case(Subject.agent(agent), fixture, "stub", name: "one")
      {:ok, _two} = contains_case(Subject.agent(agent), fixture, "stub", name: "two")

      {:ok, partial} = Atelier.run_suite(agent.id, definition, case_ids: [one.id])

      assert partial.partial
      assert partial.selection == [one.id]
      assert partial.total == 1
      refute Atelier.suite_publishable?(partial)

      {:ok, full} = Atelier.run_suite(agent.id, definition)
      refute full.partial
      assert full.total == 2
      assert Atelier.suite_publishable?(full)
    end

    test "choosing every case is not partial", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, one} = contains_case(Subject.agent(agent), fixture, "stub", name: "one")

      {:ok, run} = Atelier.run_suite(agent.id, definition, case_ids: [one.id])

      refute run.partial
    end

    test "cannot be attached to a change request as evidence", %{
      agent: agent,
      definition: live,
      fixture: fixture
    } do
      {:ok, one} = contains_case(Subject.agent(agent), fixture, "stub", name: "one")
      {:ok, _two} = contains_case(Subject.agent(agent), fixture, "stub", name: "two")

      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, _} = Atelier.save_draft(draft, %{live | system_prompt: "Be terse."}, @author)
      {:ok, cr} = Atelier.propose(Atelier.agent(agent.key), @author, %{title: "Terse"})
      {:ok, candidate} = Atelier.candidate_definition(cr)

      {:ok, partial} = Atelier.run_suite(agent.id, candidate, case_ids: [one.id])
      assert {:error, :partial_run} = Atelier.attach_test_run(cr, partial.id)

      {:ok, full} = Atelier.run_suite(agent.id, candidate)
      assert {:ok, _cr} = Atelier.attach_test_run(cr, full.id)
    end

    test "suite runs are listed with their results", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, one} = contains_case(Subject.agent(agent), fixture, "stub", name: "one")
      {:ok, run} = Atelier.run_suite(agent.id, definition, target: {:version, 1})

      [listed] = Atelier.test_runs(agent.id)
      assert listed.id == run.id
      assert listed.target_kind == "version"

      loaded = Atelier.test_run(run.id)
      assert [%{test_case_id: id, outcome: "pass"}] = loaded.results
      assert id == one.id

      assert %{^id => %{outcome: "pass"}} = Atelier.latest_results([one])
    end
  end

  describe "deleting a fixture" do
    test "is refused while an active case depends on it", %{
      agent: agent,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(Subject.agent(agent), fixture, "stub")

      assert {:error, {:in_use, [in_use]}} =
               Atelier.delete_fixture(fixture, Atelier.Test.author())

      assert in_use.id == test_case.id
      assert [dependent] = Atelier.fixture_dependents(fixture)
      assert dependent.id == test_case.id
    end

    test "can retire the cases and go ahead, deliberately", %{
      agent: agent,
      fixture: fixture
    } do
      {:ok, test_case} = contains_case(Subject.agent(agent), fixture, "stub")

      assert {:ok, _} =
               Atelier.delete_fixture(fixture, Atelier.Test.author(),
                 retire_cases: "fixture deleted"
               )

      assert is_nil(Atelier.fixture(fixture.id))

      retired = Atelier.test_case(test_case.id)
      assert retired.status == "retired"
      assert retired.retired_reason == "fixture deleted"
    end

    test "a fixture with retired cases only deletes freely", %{agent: agent, fixture: fixture} do
      {:ok, test_case} = contains_case(Subject.agent(agent), fixture, "stub")
      {:ok, _} = Atelier.retire_test_case(test_case, "no longer relevant", Atelier.Test.author())

      assert {:ok, _} = Atelier.delete_fixture(fixture, Atelier.Test.author())
    end
  end
end

defmodule Atelier.StoreTripwireTest do
  @moduledoc """
  The run path reaches the database through `Atelier.Store` and nothing else.

  A runner in a sandbox has no Repo, so a module on the run path that still
  calls one works in-process and fails there — and nothing about the in-process
  suite would say so. Here the configured Repo records every call that did not
  arrive through the store, and each part of the run path is driven with it in
  place: resolving, an agent run, a composition with a gate and a fan-out, a
  suite of agent cases, a suite of tool cases, and trace capture.

  Setup writes with the ordinary Repo; only what a runner would do is under the
  tripwire.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Compositions
  alias Atelier.Engine
  alias Atelier.Test.Seed
  alias Atelier.Traces.Capture
  alias Atelier.Tripwire

  defmodule AnyShape do
    @behaviour Atelier.Patterns.Pattern
    @impl true
    def name, do: "graph"
    @impl true
    def description, do: "Any arrangement."
    @impl true
    def normalise(topology), do: {:ok, topology}
    @impl true
    def validate(_topology), do: :ok
  end

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    previous_patterns = Application.get_env(:atelier, :patterns, [])
    Application.put_env(:atelier, :patterns, [AnyShape | previous_patterns])

    agent = Atelier.agent(Seed.conversation_key())
    definition = Atelier.published_definition(agent.key)

    {:ok, fixture} =
      Atelier.create_fixture(
        %{
          agent_id: agent.id,
          name: "tripwire",
          input: %{"messages" => [%{"role" => "user", "content" => "hello"}]}
        },
        Atelier.Test.author()
      )

    {:ok, _case} =
      Atelier.create_test_case(
        %{
          agent_id: agent.id,
          name: "answers",
          fixture_id: fixture.id,
          assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
        },
        Atelier.Test.author()
      )

    {:ok, _tool_case} =
      Atelier.create_test_case(
        %{
          subject: "tool",
          origin: "ui",
          tool_name: "code_scan",
          name: "scans a path",
          arguments: %{"path" => "/tmp"},
          assertions: [%{"tier" => "tool_schema", "kind" => "accepts", "config" => %{}}]
        },
        Atelier.Test.author()
      )

    version = composition!(agent.key)

    Tripwire.start()
    previous_repo = Application.get_env(:atelier, :repo)
    previous_store = Application.get_env(:atelier, :store)

    on_exit(fn ->
      Application.put_env(:atelier, :repo, previous_repo)
      restore(:store, previous_store)
      Application.put_env(:atelier, :patterns, previous_patterns)
    end)

    trip = fn ->
      Application.put_env(:atelier, :repo, Tripwire.Repo)
      Application.put_env(:atelier, :store, Tripwire.Store)
    end

    %{agent: agent, definition: definition, fixture: fixture, version: version, trip: trip}
  end

  defp restore(key, nil), do: Application.delete_env(:atelier, key)
  defp restore(key, value), do: Application.put_env(:atelier, key, value)

  defp composition!(agent_key) do
    {:ok, composition} =
      %Atelier.Schema.Composition{}
      |> Atelier.Schema.Composition.changeset(%{key: "tripwire", pattern: "graph"})
      |> Atelier.TestRepo.insert()

    node = fn id, reads, writes, extra ->
      Map.merge(
        %{
          "id" => id,
          "label" => id,
          "agent_key" => agent_key,
          "reads" => reads,
          "writes" => writes
        },
        extra
      )
    end

    topology = %{
      "nodes" => [
        node.("start", ["topic"], ["a"], %{}),
        node.("left", ["a"], ["l"], %{}),
        node.("right", ["a"], ["r"], %{}),
        node.("join", ["l", "r"], ["out"], %{"gate" => "approval"})
      ],
      "edges" => [
        %{"from" => "start", "to" => "left"},
        %{"from" => "start", "to" => "right"},
        %{"from" => "left", "to" => "join"},
        %{"from" => "right", "to" => "join"}
      ]
    }

    {:ok, version} =
      Compositions.create_version(composition, topology,
        supplied: ["topic"],
        status: "published"
      )

    {:ok, _} = Compositions.activate(composition, version)
    version
  end

  defp assert_clean! do
    violations = Tripwire.violations()

    assert violations == [],
           "the run path reached the Repo without the store:\n\n" <>
             Enum.map_join(violations, "\n\n", fn {function, caller} ->
               "  Repo.#{function} from\n" <> Enum.map_join(caller, "\n", &("      " <> &1))
             end)
  end

  test "the tripwire trips", %{fixture: fixture, trip: trip} do
    # One that passes forever proves nothing: a control-plane read, which is
    # allowed to use the Repo, has to be caught.
    trip.()
    assert Atelier.Fixtures.get(fixture.id)
    assert [{:get, _caller}] = Tripwire.violations()
  end

  test "resolving a definition", %{agent: agent, trip: trip} do
    trip.()

    assert %Atelier.Definition{} = Atelier.Resolver.resolve_uncached(agent.key)
    assert %Atelier.Definition{} = Atelier.Resolver.resolve(agent.key, version: 1)
    assert %Atelier.Definition{} = Atelier.Resolver.resolve(agent.key, composition: "tripwire")

    assert_clean!()
  end

  test "an agent run, and a fork of it", %{
    agent: agent,
    definition: definition,
    fixture: fixture,
    trip: trip
  } do
    trip.()

    assert {:ok, run} = Atelier.Runs.Execution.run(agent.id, definition, fixture)
    assert run.status == "completed"
    assert {:ok, forked} = Atelier.Runs.Execution.fork(run, definition)
    assert forked.parent_run_id == run.id

    assert_clean!()
  end

  test "a composition with a fan-out, a join and a gate", %{version: version, trip: trip} do
    trip.()

    assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
    assert run.status == "gated"
    assert %{"id" => "join"} = node = Engine.gated_node(run)

    assert {:ok, approved} = Engine.approve(run, node, Atelier.Actor.system())
    assert {:ok, done} = Engine.drive(approved)
    assert done.status == "completed"
    assert length(Engine.node_runs(done)) == 4

    assert_clean!()
  end

  test "a suite of agent cases", %{agent: agent, definition: definition, trip: trip} do
    trip.()

    assert {:ok, test_run} = Atelier.Tests.Runner.run_suite(agent.id, definition)
    assert test_run.total == length(test_run.results)
    assert test_run.suite_revision_id

    assert_clean!()
  end

  test "a suite of tool cases", %{trip: trip} do
    trip.()

    assert {:ok, test_run} = Atelier.Tests.Runner.run_tool_suite(tool_name: "code_scan")
    assert test_run.total == 1

    assert_clean!()
  end

  test "trace capture", %{trip: trip} do
    trip.()

    trace_id = Capture.start(agent_id: "tripwire", kind: "chat")

    Capture.emit(trace_id, "llm_message", %{
      "message" => %{"role" => "assistant", "content" => "hi"}
    })

    Capture.finish(trace_id, %{"messages" => []})
    Atelier.Test.flush_traces()

    assert_clean!()
  end
end

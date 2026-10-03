defmodule Atelier.Test.StoreWorld do
  @moduledoc """
  What `Atelier.Test.StoreConformance` reads, built in the database the ordinary
  way: the seed, a fixture and a case for one agent, and a published
  composition that fans out and joins.

  Answers:

    * `:agent_key`, `:agent_version` — an agent with a live definition, and a
      published version number of it
    * `:run_subject` — a subject to record runs against
    * `:fixture_id` — a fixture of that agent
    * `:tool_name` — a tool the catalog has a contract for
    * `:suite_subject` — a subject with at least one case
    * `:composition_key`, `:composition_version_id`,
      `:composition_node_count` — a live composition of that agent

  Installs the stub runtime, so a composition run completes without a provider.

  Test support. A host has no reason to use it.
  """

  alias Atelier.Compositions
  alias Atelier.Subject
  alias Atelier.Test.Seed

  @doc "Build the world. Call it inside a sandboxed test."
  @spec build() :: map()
  def build do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    agent = Atelier.agent(Seed.conversation_key())
    version = Atelier.Definitions.versions(agent) |> Enum.find(&(&1.status == "published"))

    {:ok, fixture} =
      Atelier.create_fixture(
        %{
          agent_id: agent.id,
          name: "conformance #{System.unique_integer([:positive])}",
          input: %{"messages" => [%{"role" => "user", "content" => "hello"}]}
        },
        Atelier.Test.author()
      )

    {:ok, _case} =
      Atelier.create_test_case(
        %{
          agent_id: agent.id,
          name: "conformance #{System.unique_integer([:positive])}",
          fixture_id: fixture.id,
          assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
        },
        Atelier.Test.author()
      )

    [contract | _] = Atelier.Tools.list()
    {composition, composition_version, node_count} = fan_out!(agent.key)

    %{
      agent_key: agent.key,
      agent_version: version.version,
      run_subject: Subject.agent(agent),
      fixture_id: fixture.id,
      tool_name: contract.name,
      suite_subject: Subject.agent(agent),
      composition_key: composition.key,
      composition_version_id: composition_version.id,
      composition_node_count: node_count
    }
  end

  defp fan_out!(agent_key) do
    node = fn id, reads, writes ->
      %{"id" => id, "label" => id, "agent_key" => agent_key, "reads" => reads, "writes" => writes}
    end

    topology = %{
      "nodes" => [
        node.("start", ["topic"], ["a"]),
        node.("left", ["a"], ["l"]),
        node.("right", ["a"], ["r"]),
        node.("join", ["l", "r"], ["out"])
      ],
      "edges" => [
        %{"from" => "start", "to" => "left"},
        %{"from" => "start", "to" => "right"},
        %{"from" => "left", "to" => "join"},
        %{"from" => "right", "to" => "join"}
      ]
    }

    key = "conformance_#{System.unique_integer([:positive])}"

    {:ok, composition} =
      %Atelier.Schema.Composition{}
      |> Atelier.Schema.Composition.changeset(%{key: key, pattern: "graph"})
      |> Atelier.Config.repo!().insert()

    {:ok, version} =
      Compositions.create_version(composition, topology,
        supplied: ["topic"],
        status: "published"
      )

    {:ok, composition} = Compositions.activate(composition, version)
    {composition, version, 4}
  end
end

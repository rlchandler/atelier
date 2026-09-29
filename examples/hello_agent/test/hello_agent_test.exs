defmodule HelloAgentTest do
  @moduledoc """
  What a host can prove about its agent without paying a provider.
  """

  use ExUnit.Case, async: false

  import Atelier.Test

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(HelloAgent.Repo)
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    :ok
  end

  describe "the agent the migration imported" do
    test "is live, and names its tool" do
      definition = Atelier.definition(HelloAgent.agent_key())

      assert definition.tools == ["clock"]
      assert definition.system_prompt =~ "{{name}}"
    end

    test "its tool has a contract, code behind it, and the two agree" do
      assert Atelier.tool_problems() == []
      assert Atelier.tool_implementation("clock") == HelloAgent.Tools.Clock
      assert Atelier.tool_fulfilment(Atelier.tool("clock")) == :ok
    end
  end

  describe "building it" do
    test "fills the prompt and binds the tool to the module" do
      {:ok, agent} = HelloAgent.build("Ada", "conv-1")

      assert agent.agent_id == "conv-1"
      assert agent.base_system_prompt =~ "is called Ada."
      refute agent.base_system_prompt =~ "{{"

      assert [%LangChain.Function{name: "clock"} = clock] = agent.tools
      assert {:ok, time} = clock.function.(%{}, %{})
      assert {:ok, _, _} = DateTime.from_iso8601(time)
    end
  end

  describe "the story composition" do
    setup do
      install_stub_runtime(
        content: fn
          %{agent_key: "story:outline"}, _input, _opts -> "1. A\n2. B\n3. C"
          %{agent_key: "story:draft"}, _input, _opts -> "A, then B, then C."
        end
      )

      :ok
    end

    test "the migration imported it with its two nodes, both pinned" do
      version = Atelier.composition_version(HelloAgent.Story.composition_key())
      nodes = version.topology["nodes"]

      assert Enum.map(nodes, & &1["label"]) == ["Outline", "Write"]
      assert Enum.map(nodes, & &1["agent_version"]) == [1, 1]
      assert Enum.map(nodes, & &1["gate"]) == [nil, "approval"]
    end

    test "runs to the gate, then to the end once approved" do
      actor = author()

      {:ok, run} = HelloAgent.Story.start("a topic", actor)
      {:gated, run, %{"label" => "Write"} = node} = HelloAgent.Story.advance(run)
      assert HelloAgent.Story.nodes(run) == [%{name: "Outline", output: "1. A\n2. B\n3. C"}]

      {:ok, run} = HelloAgent.Story.approve(run, node, actor)
      {:done, run} = HelloAgent.Story.advance(run)

      assert Enum.map(HelloAgent.Story.nodes(run), & &1.output) ==
               ["1. A\n2. B\n3. C", "A, then B, then C."]

      # The second node was handed what the first wrote.
      [_outline, write] = Atelier.node_runs(run)
      assert write.request["messages"] |> List.last() |> Map.get("content") =~ "1. A"
    end
  end

  describe "the story composition, through the driver" do
    setup do
      install_stub_runtime(
        content: fn
          %{agent_key: "story:outline"}, _input, _opts -> "1. A\n2. B\n3. C"
          %{agent_key: "story:draft"}, _input, _opts -> "A, then B, then C."
        end
      )

      :ok
    end

    test "one drive reaches the gate; the next, after approval, reaches the end" do
      request = HelloAgent.Stories.create("a topic")

      assert {:ok, :gated} = drive(request)

      request = HelloAgent.Stories.get(request.id)
      assert request.status == :awaiting_approval
      assert is_binary(request.run_id)
      assert HelloAgent.Story.nodes(Atelier.run(request.run_id)) |> length() == 1

      HelloAgent.Stories.approve(request.id, author())
      assert {:ok, :done} = drive(HelloAgent.Stories.get(request.id))

      request = HelloAgent.Stories.get(request.id)
      assert request.status == :done

      assert Enum.map(HelloAgent.Story.nodes(Atelier.run(request.run_id)), & &1.output) ==
               ["1. A\n2. B\n3. C", "A, then B, then C."]

      # Approving was recorded against the node that was gated, by the driver,
      # from the request — an approval belongs to a node, not to the run.
      approved_by = Atelier.run(request.run_id).execution["approved_by"]
      assert [{_node_id, id}] = Map.to_list(approved_by)
      assert id == author().id
    end

    test "driving again without an approval parks it again, and starts nothing new" do
      request = HelloAgent.Stories.create("a topic")
      {:ok, :gated} = drive(request)
      run_id = HelloAgent.Stories.get(request.id).run_id

      assert {:ok, :gated} = drive(HelloAgent.Stories.get(request.id))
      assert HelloAgent.Stories.get(request.id).run_id == run_id
    end

    defp drive(request), do: Atelier.Engine.Driver.drive(HelloAgent.StoryDriver, request)
  end

  describe "running it, with the runtime stubbed" do
    setup do
      install_stub_runtime(content: "Hello Ada! It is noon.")
      :ok
    end

    test "sends the rendered prompt and the tool's schema, and records a run" do
      agent = Atelier.agent(HelloAgent.agent_key())
      definition = Atelier.definition(HelloAgent.agent_key())

      {:ok, run} =
        Atelier.run(agent.id, definition, %{
          "messages" => [%{"role" => "user", "content" => "Hi!"}],
          "context" => %{"name" => "Ada"}
        })

      request = assert_request()
      assert request["system"] =~ "is called Ada."
      assert [%{"name" => "clock"}] = request["tools"]
      assert Atelier.response_text(run) == "Hello Ada! It is noon."
    end
  end
end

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

  describe "the story chain" do
    setup do
      install_stub_runtime(
        content: fn
          %{agent_key: "story:outline"}, _input, _opts -> "1. A\n2. B\n3. C"
          %{agent_key: "story:draft"}, _input, _opts -> "A, then B, then C."
        end
      )

      :ok
    end

    test "the migration imported it with its two steps, both pinned" do
      version = Atelier.chain_version(HelloAgent.Story.chain_key())

      assert Enum.map(version.steps, & &1["name"]) == ["Outline", "Write"]
      assert Enum.map(version.steps, & &1["agent_version"]) == [1, 1]
      assert Enum.map(version.steps, & &1["gate"]) == [nil, "approval"]
    end

    test "runs to the gate, then to the end once approved" do
      actor = author()

      {:ok, run} = HelloAgent.Story.start("a topic", actor)
      {:gated, run, %{"name" => "Write"}} = HelloAgent.Story.advance(run)
      assert HelloAgent.Story.steps(run) == [%{name: "Outline", output: "1. A\n2. B\n3. C"}]

      {:ok, run} = HelloAgent.Story.approve(run, actor)
      {:done, run} = HelloAgent.Story.advance(run)

      assert Enum.map(HelloAgent.Story.steps(run), & &1.output) ==
               ["1. A\n2. B\n3. C", "A, then B, then C."]

      # The second step was handed the first's answer.
      [_outline, write] = Atelier.chain_step_runs(run)
      assert write.request["messages"] |> List.last() |> Map.get("content") =~ "1. A"
    end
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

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

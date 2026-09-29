defmodule Atelier.SpendTest do
  @moduledoc """
  Whether this node may spend is the host's to say, in config, and every
  builder run and assistant turn asks before calling a provider.
  """

  use Atelier.Test.DataCase, async: false

  import Atelier.Test

  alias Atelier.Config
  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    install_stub_runtime()
    on_exit(fn -> Application.delete_env(:atelier, :spend) end)
    :ok
  end

  defp definition, do: Atelier.definition(Seed.conversation_key())
  defp input, do: %{"messages" => [%{"role" => "user", "content" => "hi"}]}

  test "unset means yes; a boolean, a function, and an MFA all answer" do
    assert Config.spend?()

    Application.put_env(:atelier, :spend, false)
    refute Config.spend?()

    Application.put_env(:atelier, :spend, fn -> true end)
    assert Config.spend?()

    Application.put_env(:atelier, :spend, {Kernel, :==, [1, 2]})
    refute Config.spend?()
  end

  test "a builder run is recorded as refused, not sent, when spend is off" do
    Application.put_env(:atelier, :spend, false)
    agent = Atelier.agent(Seed.conversation_key())

    {:ok, run} = Atelier.run(agent.id, definition(), input(), actor: author())

    assert run.status == "error"
    assert run.error =~ "may not spend"
    refute_receive {:replay_request, _}, 100
  end

  test "the refusal is knowable before the button is offered" do
    Application.put_env(:atelier, :spend, false)
    assert Atelier.run_refusal(definition(), :replay, actor: author()) =~ "may not spend"
    assert Atelier.run_refusal(definition(), :integration, actor: author()) =~ "may not spend"

    Application.delete_env(:atelier, :spend)
    assert Atelier.run_refusal(definition(), :replay, actor: author()) == nil
  end

  test "a host's own trusted run spends whether or not the switch is on" do
    Application.put_env(:atelier, :spend, false)
    agent = Atelier.agent(Seed.conversation_key())

    {:ok, run} = Atelier.run(agent.id, definition(), input(), trusted: true)

    assert run.status == "completed"
    assert_receive {:replay_request, _}
  end
end

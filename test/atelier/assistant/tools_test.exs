defmodule Atelier.Assistant.ToolsTest do
  @moduledoc """
  A surface's actions become `Atelier.Tools.Spec` — tool specs that name no
  framework, which the adapter converts — and every kind answers with text: a
  read with its data, an apply with what the page changed, a write with what
  it made, and a tool that raises with the error, so the turn goes on.
  """

  use ExUnit.Case, async: true

  alias Atelier.Assistant.Surface
  alias Atelier.Assistant.Tools

  defp spec(name, kind, run), do: Surface.tool(name, "for the test", ["value"], kind, run)

  test "a spec builds a neutral tool, not a framework's function type" do
    [tool] = Tools.build([spec("echo", :read, fn args, _ -> {:ok, args["value"]} end)], %{})

    assert %Atelier.Tools.Spec{} = tool
    assert tool.name == "echo"
    assert tool.description == "for the test"
    assert tool.schema["required"] == ["value"]
    assert {:ok, "hi"} = tool.run.(%{"value" => "hi"}, %{})
  end

  test "an apply edit round-trips through the page and answers with what changed" do
    test = self()

    page =
      spawn(fn ->
        receive do
          {:atelier_assistant, :apply, ref, from, {:put_prompt, text}} ->
            send(test, {:page_saw, text})
            send(from, {:atelier_assistant, :applied, ref, {:ok, "the prompt"}})
        end
      end)

    [tool] =
      Tools.build(
        [spec("put", :apply, fn args, _ -> {:apply, {:put_prompt, args["value"]}} end)],
        %{live: page}
      )

    assert {:ok, "applied: the prompt"} = tool.run.(%{"value" => "Be terse."}, %{})
    assert_received {:page_saw, "Be terse."}
  end

  test "a page that refuses an edit is a sentence, not a crash" do
    page =
      spawn(fn ->
        receive do
          {:atelier_assistant, :apply, ref, from, _} ->
            send(from, {:atelier_assistant, :applied, ref, {:error, "not here"}})
        end
      end)

    [tool] =
      Tools.build([spec("put", :apply, fn _, _ -> {:apply, :anything} end)], %{live: page})

    assert {:ok, "error: not here"} = tool.run.(%{}, %{})
  end

  test "a write can send the person somewhere, and a tool that raises answers with the error" do
    test = self()
    env = %{notify: fn event -> send(test, {:notified, event}) end}

    [go, boom] =
      Tools.build(
        [
          spec("go", :write, fn _, _ -> {:ok, "made it", navigate: "/there"} end),
          spec("boom", :read, fn _, _ -> raise "no" end)
        ],
        env
      )

    assert {:ok, "made it"} = go.run.(%{}, %{})
    assert_received {:notified, {:navigate, "/there"}}
    assert {:ok, "error: no"} = boom.run.(%{}, %{})
  end

  test "the context budget cuts from the end and says so" do
    long = String.duplicate("x", 100)
    assert Atelier.Assistant.Context.fit(long, 1000) == long
    cut = Atelier.Assistant.Context.fit(long, 40)
    assert String.starts_with?(cut, String.duplicate("x", 40))
    assert cut =~ "cut here"
  end
end

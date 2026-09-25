defmodule HelloAgentWeb.GreetLiveTest do
  @moduledoc """
  The page runs the agent and shows what came back. The agent itself is
  swapped for a stand-in here — what is under test is the page.
  """

  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint HelloAgentWeb.Endpoint

  defmodule StubGreeter do
    def greet("Grace", _conversation_id), do: {:ok, "Hello Grace! It is noon."}
    def greet(_name, _conversation_id), do: {:error, :provider_down}
  end

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(HelloAgent.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(HelloAgent.Repo, {:shared, self()})
    Application.put_env(:hello_agent, :greeter, StubGreeter)
    on_exit(fn -> Application.delete_env(:hello_agent, :greeter) end)
    {:ok, conn: build_conn()}
  end

  test "greets the name typed in", %{conn: conn} do
    {:ok, view, html} = live(conn, "/greet")
    assert html =~ "Greet me"

    view |> form("form", name: "Grace") |> render_submit()

    assert render_async(view) =~ "Hello Grace! It is noon."
  end

  test "shows a failure rather than hiding it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/greet")

    view |> form("form", name: "Nobody") |> render_submit()

    assert render_async(view) =~ "provider_down"
  end

  test "ignores an empty name", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/greet")

    refute view |> form("form", name: "  ") |> render_submit() =~ "Greeting…"
  end
end

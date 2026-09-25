defmodule HelloAgentWebTest do
  @moduledoc "The builder's screens answer on this app's endpoint."

  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  @endpoint HelloAgentWeb.Endpoint

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(HelloAgent.Repo)
    {:ok, conn: build_conn()}
  end

  test "the root points at the greeting page", %{conn: conn} do
    assert redirected_to(get(conn, "/")) == "/greet"
  end

  test "the agent index lists the imported agent", %{conn: conn} do
    html = conn |> get("/atelier") |> html_response(200)

    assert html =~ "hello"
    assert html =~ ~s(src="/assets/js/app.js")
  end

  test "the agent's own page shows its live prompt and tool", %{conn: conn} do
    html = conn |> get("/atelier/hello") |> html_response(200)

    assert html =~ "cheerful greeter"
    assert html =~ "clock"
  end

  test "the tool catalog links the contract to its module", %{conn: conn} do
    html = conn |> get("/atelier/tools/clock") |> html_response(200)

    assert html =~ "HelloAgent.Tools.Clock"
  end
end

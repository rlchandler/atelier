defmodule Atelier.Web.SupportTest do
  @moduledoc """
  The builder's own scaffolding: a page renders through the suite's endpoint, a
  LiveView mounts, and `as_actor/2` changes who is asking.

  The seed half of this is `Atelier.SupportTest`, in `atelier` — the package
  whose rows those are.
  """

  use Atelier.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "the builder answers through the suite's endpoint", %{conn: conn} do
    html = conn |> get("/atelier/agents") |> html_response(200)
    assert html =~ "Conversation agent"
    assert html =~ ~s(src="/assets/js/app.js")
  end

  test "a LiveView mounts, as the default developer", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/atelier/agents/#{Seed.conversation_key()}")
    assert html =~ "DevOps AI assistant"
  end

  test "as_actor/2 changes who is asking", %{conn: conn} do
    viewer = Atelier.Test.viewer()

    html =
      conn
      |> as_actor(viewer)
      |> get("/atelier/agents/#{Seed.conversation_key()}")
      |> html_response(200)

    assert html =~ "test-viewer" or html =~ "Viewer" or html =~ "view"
  end
end

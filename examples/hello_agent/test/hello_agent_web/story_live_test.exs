defmodule HelloAgentWeb.StoryLiveTest do
  @moduledoc """
  The page drives the chain to its gate, and past it once approved.

  The chain runs through the library's runner, which asks the configured
  runtime for each step — so the stub runtime answers per agent and nothing
  is paid for.
  """

  use ExUnit.Case, async: false

  import Atelier.Test
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint HelloAgentWeb.Endpoint

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(HelloAgent.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(HelloAgent.Repo, {:shared, self()})

    install_stub_runtime(
      content: fn
        %{agent_key: "story:outline"}, _input, _opts -> "1. A cat\n2. A hat\n3. A nap"
        %{agent_key: "story:draft"}, _input, _opts -> "The cat found a hat and napped in it."
      end
    )

    {:ok, conn: build_conn()}
  end

  test "outlines, parks at the gate, and writes once approved", %{conn: conn} do
    {:ok, view, html} = live(conn, "/story")
    assert html =~ "Write a story"

    view |> form("form", topic: "a cat") |> render_submit()

    gated = render_async(view)
    assert gated =~ "1. A cat"
    assert gated =~ "Approve the outline"
    refute gated =~ "napped"

    view |> element("button", "Approve the outline") |> render_click()

    done = render_async(view)
    assert done =~ "The cat found a hat and napped in it."
    assert done =~ "/atelier/chains/story/traces/"
  end

  test "ignores an empty topic", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/story")

    refute view |> form("form", topic: " ") |> render_submit() =~ "Outlining"
  end
end

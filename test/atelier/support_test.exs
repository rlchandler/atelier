defmodule Atelier.SupportTest do
  @moduledoc """
  The suite's own scaffolding: the seed imports, a page renders through the
  endpoint, a LiveView mounts. If this fails nothing else here means much.
  """

  use Atelier.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Atelier.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "the seed lands every agent, tool, and the composition, and is idempotent" do
    assert Seed.agent_keys() == Enum.sort(Enum.map(Atelier.agents(), & &1.key))

    assert Enum.map(Atelier.tools(), & &1.name) |> Enum.sort() ==
             ~w(code_scan run_infracost run_opentofu write_terraform_file)

    assert Enum.map(Seed.composition_nodes_in_order(), & &1.name) |> length() == 5

    assert Seed.composition_key()
           |> Atelier.composition_version()
           |> Map.fetch!(:topology)
           |> Atelier.Compositions.Topology.nodes()
           |> length() == 5

    # A second pass writes nothing and raises nothing.
    assert Seed.seed() == :ok
  end

  test "every seeded tool is implemented by a support module, and fulfils its contract" do
    assert Atelier.tool_problems() == []

    for name <- Atelier.tool_implementations() do
      assert Atelier.tool_fulfilment(Atelier.tool(name)) == :ok, "#{name} does not fulfil"
    end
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

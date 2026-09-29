defmodule Atelier.Web.CompositionScreensTest do
  @moduledoc """
  The composition screens: the index, the live arrangement, the draft editor,
  and a run followed node by node.

  What these defend is the path a change to an arrangement has to take. A
  composition can be authored, edited and proposed from the builder, and it
  cannot be published from any of those screens — the change request is the
  only door, the same one an agent's prompt goes through.
  """

  use Atelier.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Atelier.Compositions
  alias Atelier.Test.Seed

  @author Atelier.actor("ryan", permissions: [:view, :draft, :execute])
  @viewer Atelier.actor("sam", permissions: [:view])

  setup do
    Seed.seed()
    :ok
  end

  defp key, do: Seed.composition_key()

  describe "the index" do
    test "lists every composition with its pattern and live version", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/atelier/agents/compositions")

      assert html =~ "Compositions"
      assert html =~ key()
      assert html =~ "chain"
      assert html =~ "v1"
    end

    test "a new one is authored from here and lands on its own page", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/compositions")

      view |> element("button[phx-click=toggle_create]") |> render_click()

      {:error, {:live_redirect, %{to: to}}} =
        view
        |> form("form[phx-submit=create]", %{
          "key" => "release_notes",
          "name" => "Release notes",
          "pattern" => "chain",
          "agent_key" => Seed.conversation_key()
        })
        |> render_submit()

      assert to == "/atelier/agents/compositions/release_notes"

      # A draft, and nothing live: authoring is not publishing.
      composition = Compositions.get("release_notes")
      assert composition.draft_version_id
      assert composition.active_version_id == nil
    end

    test "a key that is already taken is refused with a reason", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/compositions")

      view |> element("button[phx-click=toggle_create]") |> render_click()

      html =
        view
        |> form("form[phx-submit=create]", %{
          "key" => key(),
          "pattern" => "chain",
          "agent_key" => Seed.conversation_key()
        })
        |> render_submit()

      assert html =~ "already exists"
    end

    test "a viewer is not offered the button", %{conn: conn} do
      {:ok, _view, html} = conn |> as_actor(@viewer) |> live("/atelier/agents/compositions")

      refute html =~ "New composition"
    end
  end

  describe "one composition" do
    test "shows every node, its agent and the version it pins", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/#{key()}")

      assert html =~ "Nodes, in run order"
      assert html =~ "Terraform Generator"
      assert html =~ "infra_build:terraform-generator"
      assert html =~ "v1"

      # The node id is on the page, because it is what a trace and an
      # assertion refer to.
      [node | _] = Compositions.active_version(key()).topology["nodes"]
      assert html =~ node["id"]
    end

    test "says so when there is no composition under that key", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/not-a-composition")

      assert html =~ "No composition under"
    end
  end

  describe "the draft" do
    test "landing on it opens a draft and leaves the live version alone", %{conn: conn} do
      live_before = Compositions.active_version(key())

      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/#{key()}/draft")

      assert html =~ "draft v"
      draft = Compositions.draft(Compositions.get(key()))
      assert draft.status == "draft"
      assert Compositions.active_version(key()).id == live_before.id
    end

    test "a node is added, reordered and removed, and each change saves at once",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/#{key()}/draft")

      before = length(nodes_of_draft())

      view |> element("button[phx-click=toggle_add]") |> render_click()

      html =
        view
        |> form("form[phx-submit=add_node]", %{
          "agent_key" => Seed.conversation_key(),
          "label" => "Summarise"
        })
        |> render_submit()

      assert html =~ "Added"
      assert length(nodes_of_draft()) == before + 1
      assert List.last(nodes_of_draft())["label"] == "Summarise"

      # Moving it up keeps its id: the identity is the id, not the position.
      added = List.last(nodes_of_draft())

      view
      |> element("button[phx-value-position='#{before + 1}'][phx-value-direction=up]")
      |> render_click()

      assert Enum.at(nodes_of_draft(), before - 1)["id"] == added["id"]

      view
      |> element("button[phx-click=remove_node][phx-value-position='#{before}']")
      |> render_click()

      assert length(nodes_of_draft()) == before
      refute Enum.any?(nodes_of_draft(), &(&1["id"] == added["id"]))
    end

    test "the settings dialog offers the host's verifications and saves one", %{conn: conn} do
      previous = Application.get_env(:atelier, :engine_host)
      Application.put_env(:atelier, :engine_host, __MODULE__.Host)
      on_exit(fn -> Application.put_env(:atelier, :engine_host, previous) end)

      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/#{key()}/draft")

      html =
        view |> element("button[phx-click=edit_node][phx-value-position='1']") |> render_click()

      # Rendered from the pattern's own settings list, not from a form this
      # screen knows the shape of.
      assert html =~ "Hand-off"
      assert html =~ "Gate"
      assert html =~ "shape-check"

      view
      |> form("form[phx-submit=save_node]", %{
        "position" => "1",
        "label" => "Renamed",
        "pin" => "live",
        "gate" => "approval",
        "verify" => "shape-check"
      })
      |> render_submit()

      [first | _] = nodes_of_draft()
      assert first["label"] == "Renamed"
      assert first["gate"] == "approval"
      assert first["verify"] == "shape-check"
      assert first["follow_live"] == true
    end

    test "proposing opens a change request, and the draft cannot publish itself",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/#{key()}/draft")

      view |> element("button[phx-click=toggle_propose]") |> render_click()

      html =
        view
        |> form("form[phx-submit=propose]", %{"title" => "Rename the first node"})
        |> render_submit()

      assert html =~ "Somebody else has to approve it"

      subject = Atelier.Subject.composition(Compositions.get(key()))
      assert [request] = Atelier.change_requests_for(subject)
      assert request.status == "open"

      # The live version is what it was: a proposal is not a publish.
      assert Compositions.active_version(key()).version == 1
    end

    test "a viewer sees the draft and cannot change it", %{conn: conn} do
      {:ok, draft} = Compositions.open_draft(Compositions.get(key()), @author)

      {:ok, _view, html} =
        conn |> as_actor(@viewer) |> live("/atelier/agents/compositions/#{key()}/draft")

      assert html =~ "draft v#{draft.version}"
      refute html =~ "Add a node"
      refute html =~ "Discard Draft"
    end
  end

  describe "a run, node by node" do
    setup do
      Atelier.Test.install_stub_runtime()

      {:ok, run} =
        Atelier.run_composition(
          Atelier.composition_version(key()),
          %{
            "messages" => [%{"role" => "user", "content" => "a small app"}],
            "workdir" => "/tmp/x",
            "plan_json" => "{}"
          },
          mode: :stubbed
        )

      %{run: run}
    end

    test "the index lists it, and one run shows every node", %{conn: conn, run: run} do
      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/traces")
      assert html =~ String.slice(run.id, 0, 8)

      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/#{key()}/traces/#{run.id}")

      assert html =~ "Generate Infrastructure List"
      assert html =~ "Run Plan"
      assert html =~ "Received"
      assert html =~ "Wrote"
    end

    test "a run of another composition is not shown under this one", %{conn: conn, run: run} do
      {:ok, composition, version} =
        Compositions.create(
          "other",
          "chain",
          [
            %{"label" => "Only", "agent_key" => Seed.conversation_key()}
          ],
          status: "published",
          supplied: ["messages"]
        )

      {:ok, _} = Compositions.activate(composition, version)

      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/other/traces/#{run.id}")

      assert html =~ "No such run of this composition"
    end
  end

  defmodule Host do
    @behaviour Atelier.Engine.Host

    @impl true
    def verifications,
      do: [%{name: "shape-check", description: "the answer has the shape the next node reads"}]

    @impl true
    def verify(_run, _node, _name, _answer), do: :ok
  end

  defp nodes_of_draft do
    Compositions.get(key())
    |> Compositions.draft()
    |> Map.fetch!(:topology)
    |> Atelier.Compositions.Topology.nodes()
  end
end

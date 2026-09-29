defmodule Atelier.Web.PatternScreensTest do
  @moduledoc """
  The builder against an arrangement that is not a line.

  The composition screens were written when a chain was the only pattern, and
  what they knew about editing was add, remove, move and settings — four
  operations that cannot express an edge. A graph without edge editing is not
  editable, so this is what the fifth pattern needed from the screens.
  """

  use Atelier.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Test.Seed

  @author Atelier.actor("ryan", permissions: [:view, :draft, :execute, :publish])

  setup do
    Seed.seed()
    :ok
  end

  defp graph! do
    authored = %{
      "nodes" => [
        %{
          "id" => "n1",
          "label" => "Read",
          "agent_key" => Seed.conversation_key(),
          "reads" => ["messages"],
          "writes" => ["ticket"]
        },
        %{
          "id" => "n2",
          "label" => "Reply",
          "agent_key" => Seed.conversation_key(),
          "reads" => ["ticket"],
          "writes" => ["reply"]
        },
        %{
          "id" => "n3",
          "label" => "Check",
          "agent_key" => Seed.conversation_key(),
          "reads" => ["reply"],
          "writes" => ["verdict"]
        }
      ],
      "edges" => [%{"from" => "n1", "to" => "n2"}, %{"from" => "n2", "to" => "n3"}]
    }

    {:ok, composition, version} =
      Compositions.create("triage", "graph", authored,
        status: "published",
        supplied: ["messages"]
      )

    {:ok, _} = Compositions.activate(composition, version)

    # Re-read: the struct `create/4` handed back predates the activation, and a
    # draft can only be opened from a composition that has a live version.
    Compositions.get("triage")
  end

  defp draft_edges do
    "triage"
    |> Compositions.get()
    |> Compositions.draft()
    |> Map.fetch!(:topology)
    |> Topology.edges()
  end

  describe "the index" do
    test "offers every pattern this build knows, each with what it is for", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/compositions")

      html = view |> element("button[phx-click=toggle_create]") |> render_click()

      for pattern <- ~w(chain router parallel_judge graph) do
        assert html =~ pattern
      end

      # The description is what tells somebody which one they want, and a list of
      # bare names would make the choice a guess.
      assert html =~ "takes one branch"
      assert html =~ "one judge reads them all"
    end
  end

  describe "the draft's edges" do
    test "are listed with what each one is taken on", %{conn: conn} do
      graph!()

      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/triage/draft")

      assert html =~ "Edges"
      assert html =~ "Read"
      assert html =~ "Reply"
      assert html =~ "always"
    end

    test "a new one is connected, with a condition, and saved to the draft", %{conn: conn} do
      graph!()

      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/triage/draft")

      view |> element("button[phx-click=toggle_edges]") |> render_click()

      html =
        view
        |> form("form[phx-submit=connect]", %{
          "from" => "n3",
          "to" => "n2",
          "condition" => "equals",
          "condition_key" => "verdict",
          "condition_value" => "retry"
        })
        |> render_submit()

      assert html =~ "Connected them"

      # A loop back to an earlier node — a retry, conditional on the check — and
      # legal, because something still starts the run and the engine's
      # reachability is cycle-safe. A loop with *nothing* outside it is refused,
      # which is the next test.
      assert %{"when" => condition} = Enum.find(draft_edges(), &(&1["from"] == "n3"))
      assert condition == %{"key" => "verdict", "equals" => "retry"}

      # And the screen says what it is taken on, in words rather than as JSON.
      assert render(view) =~ "when verdict is"
    end

    test "one is removed, and the arrangement is refused if that strands a node",
         %{conn: conn} do
      graph!()

      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/triage/draft")

      html =
        view
        |> element("button[phx-click=disconnect][phx-value-from=n1]")
        |> render_click()

      # Removing the only edge leaves Reply reading something nothing before it
      # writes, and the draft refuses rather than storing an arrangement that
      # cannot run. The screen says why.
      assert html =~ "Could not change the draft"
      assert html =~ "which nothing before it writes"

      assert Enum.any?(draft_edges(), &(&1["from"] == "n1" and &1["to"] == "n2"))
    end

    test "an edge that leaves the run with nowhere to start is refused", %{conn: conn} do
      graph!()

      {:ok, view, _html} = live(conn, "/atelier/agents/compositions/triage/draft")

      view |> element("button[phx-click=toggle_edges]") |> render_click()

      html =
        view
        |> form("form[phx-submit=connect]", %{"from" => "n2", "to" => "n1", "condition" => ""})
        |> render_submit()

      # n1 → n2 → n1 is a cycle with nothing outside it: the run has nowhere to
      # begin. Refused before it is stored, with the reason on the screen.
      assert html =~ "somewhere to start"
      refute Enum.any?(draft_edges(), &(&1["from"] == "n2" and &1["to"] == "n1"))
    end

    test "a viewer sees the edges and cannot change them", %{conn: conn} do
      composition = graph!()
      {:ok, _draft} = Compositions.open_draft(composition, @author)
      viewer = Atelier.actor("sam", permissions: [:view])

      {:ok, _view, html} =
        conn |> as_actor(viewer) |> live("/atelier/agents/compositions/triage/draft")

      assert html =~ "Edges"
      refute html =~ "Connect two nodes"
    end
  end

  describe "a router on screen" do
    test "its branches read as conditions rather than as ids", %{conn: conn} do
      authored = %{
        "decide" => %{
          "agent_key" => Seed.conversation_key(),
          "label" => "Classify",
          "writes" => "route"
        },
        "branches" => [
          %{
            "when" => %{"equals" => "refund"},
            "agent_key" => Seed.conversation_key(),
            "label" => "Refund",
            "writes" => ["refund"]
          },
          %{
            "otherwise" => true,
            "agent_key" => Seed.conversation_key(),
            "label" => "Anything else",
            "writes" => ["general"]
          }
        ]
      }

      {:ok, composition, version} =
        Compositions.create("support", "router", authored,
          status: "published",
          supplied: ["messages"]
        )

      {:ok, _} = Compositions.activate(composition, version)

      {:ok, _view, html} = live(conn, "/atelier/agents/compositions/support/draft")

      assert html =~ "when route is"
      assert html =~ "refund"
      assert html =~ "otherwise"
    end
  end
end

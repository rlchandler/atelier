defmodule Atelier.Web.BundleScreenTest do
  @moduledoc """
  Taking a backup and restoring one, without shell access.

  The database is now the only copy of these prompts. That is a defensible
  decision only if somebody who is not at a terminal can get a copy out and put
  one back — so the download and the upload are the two things this defends,
  along with the restraint they land under: reading a bundle in can create and
  it can draft, and it cannot publish.
  """

  use Atelier.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup do
    Atelier.Test.Seed.seed()
    :ok
  end

  describe "the download" do
    test "serves this database as a bundle a migration could read", %{conn: conn} do
      conn = get(conn, "/atelier/agents/bundle.json")

      assert conn.status == 200

      assert ["attachment; filename=\"atelier-" <> _] =
               get_resp_header(conn, "content-disposition")

      assert {:ok, bundle} = Atelier.decode_export(conn.resp_body)
      assert bundle["kind"] == "atelier_bundle"

      keys = Enum.map(bundle["agents"], & &1["definition"]["agent_key"])
      for key <- Atelier.Test.Seed.agent_keys(), do: assert(key in keys)

      # That it is well-formed JSON is the least of it. The round-trip below is
      # what says it is the artifact the rest of the system reads.
    end

    test "the bundle it serves round-trips into an emptied database", %{conn: conn} do
      # What a backup is for. Anything less than this is a file that looks
      # like a backup.
      taken = get(conn, "/atelier/agents/bundle.json").resp_body

      for table <- ~w(atelier_test_cases atelier_fixtures atelier_agent_versions atelier_agents
                      atelier_composition_versions atelier_compositions) do
        Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM #{table}", [])
      end

      Atelier.invalidate_all()
      assert Atelier.agents() == []

      {:ok, result} = Atelier.import_bundle(taken)

      assert result.written != []
      assert Atelier.published_definition(Atelier.Test.Seed.conversation_key())

      gates =
        "infra_build"
        |> Atelier.composition_version()
        |> Map.fetch!(:topology)
        |> Atelier.Compositions.Topology.nodes()
        |> Map.new(&{&1["label"], &1["gate"]})

      assert gates["Run Plan"] == "approval"
    end
  end

  describe "one row's download" do
    test "the agents index offers one per agent", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents")

      key = Atelier.Test.Seed.conversation_key()
      assert html =~ ~s|href="/atelier/agents/#{URI.encode_www_form(key)}/bundle.json"|
    end

    test "an agent's bundle is that agent and the contracts it names", %{conn: conn} do
      key = Atelier.Test.Seed.conversation_key()

      conn = get(conn, "/atelier/agents/#{URI.encode_www_form(key)}/bundle.json")

      assert conn.status == 200
      {:ok, decoded} = Atelier.decode_export(conn.resp_body)

      assert Enum.map(decoded["agents"], & &1["definition"]["agent_key"]) == [key]
      refute Map.has_key?(decoded, "compositions")
      assert Enum.map(decoded["middleware"], & &1["name"]) == ~w(ConversationTitle Summarization)
    end

    # The composition index that offers this link per row is item 2.11; the
    # download itself is here, and is what a backup depends on.
    test "a composition's bundle carries the agents its nodes pin", %{conn: conn} do
      conn = get(conn, "/atelier/agents/compositions/infra_build/bundle.json")

      assert conn.status == 200
      {:ok, decoded} = Atelier.decode_export(conn.resp_body)

      node_keys =
        decoded["compositions"]
        |> hd()
        |> Map.fetch!("topology")
        |> Atelier.Compositions.Topology.nodes()
        |> Enum.map(& &1["agent_key"])

      carried = Enum.map(decoded["agents"], & &1["definition"]["agent_key"])

      assert Enum.sort(carried) == Enum.sort(node_keys)
    end

    test "the filename names what is in it, without the key's punctuation", %{conn: conn} do
      key = Atelier.Test.Seed.onboarding_key("user_base_analysis")

      conn = get(conn, "/atelier/agents/#{URI.encode_www_form(key)}/bundle.json")

      # `onboarding:user_base_analysis` is not a filename anybody wants to find
      # out about from their operating system.
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "onboarding-user_base_analysis-"
      refute disposition =~ ":"
    end

    test "a key nothing matches is a 404, not an empty bundle", %{conn: conn} do
      assert get(conn, "/atelier/agents/not-an-agent/bundle.json").status == 404

      assert get(conn, "/atelier/agents/compositions/not-a-composition/bundle.json").status ==
               404
    end
  end

  describe "reading one in" do
    test "the screen offers both the download and the upload", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/environments")

      assert html =~ ~s|href="/atelier/agents/bundle.json"|
      assert html =~ "Read it in"
      assert html =~ "Open a draft for it, or update the draft already open"
    end

    test "says what it did, and says what it left alone", %{conn: conn} do
      {:ok, live, _html} = live(conn, "/atelier/agents/environments")

      # The database already has everything in its own bundle, so the honest
      # report is "already here" rather than a row count.
      html = upload_bundle(live, Atelier.export_bundle())

      assert html =~ "Already here, left alone"
      assert html =~ Atelier.Test.Seed.conversation_key()
    end

    test "refuses a bundle from a format this build does not know", %{conn: conn} do
      {:ok, live, _html} = live(conn, "/atelier/agents/environments")

      later = Jason.encode!(%{"kind" => "atelier_bundle", "format_version" => 99, "agents" => []})

      html = upload_bundle(live, later)

      # Half-reading it would drop whatever this build does not understand,
      # silently, into the database production runs from.
      assert html =~ "format v99"
    end

    test "refuses a file that is not a bundle", %{conn: conn} do
      {:ok, live, _html} = live(conn, "/atelier/agents/environments")

      html = upload_bundle(live, Jason.encode!(%{"kind" => "something_else"}))

      assert html =~ "not an Atelier bundle"
    end

    test "lands a differing definition as a draft, leaving the live version alone", %{conn: conn} do
      key = Atelier.Test.Seed.conversation_key()
      live_before = Atelier.published_definition(key)

      incoming = Atelier.bundle([%{live_before | system_prompt: "From the backup."}])

      {:ok, view, _html} = live(conn, "/atelier/agents/environments")
      render_change(view, "on_conflict", %{"on_conflict" => "draft"})

      html = upload_bundle(view, incoming)

      assert html =~ "Landed as drafts"

      # What production runs did not change because somebody restored a file.
      assert Atelier.published_definition(key).system_prompt == live_before.system_prompt

      assert {:ok, drafted} = Atelier.draft_definition(Atelier.agent(key))
      assert drafted.system_prompt == "From the backup."
    end
  end

  defp upload_bundle(view, contents) do
    upload =
      file_input(view, "form[phx-submit=import_bundle]", :bundle, [
        %{name: "bundle.json", content: contents, type: "application/json"}
      ])

    render_upload(upload, "bundle.json")
    render_submit(element(view, "form[phx-submit=import_bundle]"))
  end
end

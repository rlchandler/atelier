defmodule Atelier.Web.ScreensTest do
  @moduledoc """
  The builder's screens, mounted from the library's own router macro into the
  suite's endpoint.

  These assert the integration rather than the markup: that the macro produces
  routes a host can reach, that the mount prefix survives into link building,
  and that the pages render a real definition rather than an empty shell.
  Every request arrives as the suite's default developer, who may do
  everything; `as_actor/2` asks as somebody else.
  """

  use Atelier.ConnCase, async: false
  use Atelier.ObservabilityCase

  import Phoenix.LiveViewTest

  alias Atelier.Seed

  @author Atelier.actor("ryan", permissions: [:view, :draft])

  # The seed's chain names two verifications. A host implements them; the
  # suite stands one in that offers the names and passes everything, so a run
  # completes and the step dialog has something to list.
  defmodule ChainHost do
    @behaviour Atelier.Chains.Host

    @impl true
    def verifications do
      [
        %{
          name: "terraform",
          description:
            "the HCL validates and every planned component's file was written to the run's directory"
        },
        %{name: "plan", description: "the plan step produced a usable OpenTofu plan"}
      ]
    end

    @impl true
    def verify(_chain_run, _step, _name), do: :ok
  end

  defp with_chain_host do
    previous = Application.get_env(:atelier, :chain_host)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:atelier, :chain_host, previous),
        else: Application.delete_env(:atelier, :chain_host)
    end)

    Application.put_env(:atelier, :chain_host, __MODULE__.ChainHost)
    :ok
  end

  # Running a fixture is a dialog now: pick it, pick the mode, run. The default
  # target is the open draft when there is one, else the live version.
  defp run_first_fixture(view) do
    view |> element("button[phx-click=run_fixture]") |> render_click()
    view |> form("form[phx-submit=rt_run]") |> render_submit()
  end

  describe "the index" do
    test "explains itself rather than showing a bare empty table", %{conn: conn} do
      # Every agent arrives with the import migration, so an empty index means
      # a database that has not been migrated — deliberately made here, because
      # it is the only way it now happens.
      for key <- Seed.agent_keys() do
        Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM atelier_agents WHERE key = $1", [
          key
        ])
      end

      {:ok, _live, html} = live(conn, "/atelier/agents")

      # The likely cause named, because "an install with no agents" and "a
      # deploy whose migrations have not run" look identical from here.
      assert html =~ "No agents in this database"
      assert html =~ "migrations have not run yet"
    end

    test "lists every agent with its live version", %{conn: conn} do
      Seed.seed()

      {:ok, _live, html} = live(conn, "/atelier/agents")

      assert html =~ "conversation"
      assert html =~ "Conversation agent"
      assert html =~ "v1"

      # An agent's `origin` is no longer on any screen. It says one of two
      # things, neither interesting once you know the agent is there, and a
      # column of them was width this table wanted for the keys. It still
      # decides whether an agent with no live version reads as "unpublished" or
      # "no live version", which is the part anybody looks at.
      refute html =~ "imported"
    end

    test "links to each agent under the mount prefix it was mounted at", %{conn: conn} do
      Seed.seed()

      {:ok, _live, html} = live(conn, "/atelier/agents")

      assert html =~ ~s|href="/atelier/agents/conversation"|
    end
  end

  describe "authoring a new agent" do
    setup do
      Seed.seed()
      Atelier.seed_middleware_contracts()
      :ok
    end

    test "the index offers it, and the form lands in the draft editor", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents")
      assert html =~ ~s|href="/atelier/agents/new"|

      {:ok, view, html} = live(conn, "/atelier/agents/new")
      assert html =~ "no live version"

      view
      |> form("form[phx-submit=create]", %{
        "key" => "support:triage",
        "name" => "Support triage",
        "provider" => "anthropic",
        "model" => "claude-sonnet-5",
        "system_prompt" => "You triage tickets."
      })
      |> render_submit()

      agent = Atelier.agent("support:triage")
      assert agent.origin == "authored"
      assert is_nil(agent.active_version_id)

      # The draft editor opens on it; the diff panel reads the prompt as new.
      {:ok, _view, html} = live(conn, "/atelier/agents/support%3Atriage/draft")
      assert html =~ "You triage tickets."
      assert html =~ "system_prompt"

      # The index and the agent's page say it is unpublished, not unmanaged.
      {:ok, _view, html} = live(conn, "/atelier/agents")
      assert html =~ "unpublished"

      {:ok, _view, html} = live(conn, "/atelier/agents/support%3Atriage")
      assert html =~ "Not yet published"
      assert html =~ "Open the draft"
    end

    test "a bad key or a taken key is refused with a reason", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/new")

      html =
        view |> form("form[phx-submit=create]", %{"key" => "Support Triage"}) |> render_submit()

      assert html =~ "not a key a host could ask for"

      html =
        view |> form("form[phx-submit=create]", %{"key" => "conversation"}) |> render_submit()

      assert html =~ "already an agent under conversation"
    end

    test "duplicate pre-fills from the source agent", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/atelier/agents/conversation")
      assert html =~ ~s|href="/atelier/agents/new?from=conversation"|

      {:ok, view, html} = live(conn, "/atelier/agents/new?from=conversation")
      assert html =~ "DevOps AI assistant"

      view
      |> form("form[phx-submit=create]", %{"key" => "conversation-copy", "name" => "Copy"})
      |> render_submit()

      {:ok, definition} =
        Atelier.definition_from_map(Atelier.draft(Atelier.agent("conversation-copy")).definition)

      assert definition.system_prompt =~ "DevOps AI assistant"
      assert definition.tools == Atelier.published_definition("conversation").tools
    end
  end

  describe "agent detail" do
    setup do
      Seed.seed()
      :ok
    end

    test "shows the full definition, not just the prompt", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation")

      assert html =~ "System prompt"
      assert html =~ "DevOps AI assistant"
      assert html =~ "Model"
      assert html =~ "Tools"

      {:ok, _versions, versions_html} =
        live(conn, "/atelier/agents/conversation/versions")

      assert versions_html =~ "v1"
    end

    test "renders an agent key containing a colon", %{conn: conn} do
      key = Seed.onboarding_key("user_base_analysis")

      {:ok, _live, html} = live(conn, "/atelier/agents/#{URI.encode(key)}")

      assert html =~ "Structured output"
      assert html =~ "onboarding_step"
    end

    test "marks a locked middleware entry, from its contract", %{conn: conn} do
      Atelier.seed_middleware_contracts()
      key = Seed.onboarding_key("user_base_analysis")

      {:ok, _live, html} = live(conn, "/atelier/agents/#{URI.encode(key)}")

      # A description belongs to the middleware rather than to one agent's
      # mention of it, so it reads the same wherever the name appears.
      assert html =~ "OnboardingStructured"
      assert html =~ "structured output"
      # Nothing is mandatory: the capture middleware is the runtime's, so a
      # contract describes a choice rather than removing one.
      refute html =~ "locked"
    end

    test "says so when there is no agent under that key", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/not-a-real-agent")

      assert html =~ "There is no agent under"
    end

    test "explains a runtime-assembled prompt rather than showing an empty box", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/dashboard_chat")

      assert html =~ "Assembled at runtime"
    end
  end

  describe "version detail" do
    setup do
      Seed.seed()
      :ok
    end

    test "renders the frozen definition with its provenance", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/versions/1")

      assert html =~ "Provenance"
      assert html =~ "imported"
      assert html =~ "Content hash"
      assert html =~ "DevOps AI assistant"
    end

    test "says so for a version that does not exist", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/versions/99")

      assert html =~ "No such version"
    end
  end

  describe "the draft editor" do
    setup do
      Seed.seed()
      Atelier.Test.install_stub_runtime()
      :ok
    end

    test "landing on it opens a draft and holds it, leaving the live version alone", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      html = render(view)

      # The editor, not a preview: nothing to click through.
      assert html =~ "DevOps AI assistant"
      assert html =~ "Save Draft"
      refute html =~ "No draft open"

      agent = Atelier.agent("conversation")
      assert Atelier.draft(agent)
      assert Atelier.published_definition("conversation").system_prompt =~ "DevOps AI assistant"
    end

    test "tools are picked from the catalog, not typed", %{conn: conn} do
      # Tool selection is a modal on the draft, not a page of its own: it is one
      # of the three things a draft *is*, and it should not take the page from
      # the prompt to say so.
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      view |> element("button[phx-value-which=tools]") |> render_click()

      html = view |> element("input[phx-value-name='run_infracost']") |> render_click()

      # A real checkbox now, rather than "[x]" drawn in a button — so the
      # assertion is that the box is checked and named, not that a particular
      # two characters were rendered.
      assert html =~ ~r/<input[^>]+checked[^>]*phx-value-name="run_infracost"/
      assert html =~ "tools"
    end

    test "selecting a tool with no implementation says it cannot be published", %{conn: conn} do
      {:ok, _} =
        Atelier.upsert_tool(%{name: "not_written_yet", input_schema: %{"type" => "object"}})

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      view |> element("button[phx-value-which=tools]") |> render_click()

      view |> element("input[phx-value-name='not_written_yet']") |> render_click()
      html = view |> element("button[phx-click=close_modal]", "Done") |> render_click()

      # Said on the draft itself, beside the tool it is about, rather than only
      # inside the modal you have just closed.
      assert html =~ "no implementation"
      assert html =~ "not_written_yet"
    end

    test "editing shows what changed, without saving", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      html =
        view
        |> form("form[phx-change=change]", %{"system_prompt" => "You are terse."})
        |> render_change()

      assert html =~ "system_prompt"
      refute html =~ "Nothing changed yet"
    end

    test "saving persists to the draft and leaves the live version alone", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      view
      |> form("form[phx-change=change]", %{"system_prompt" => "You are terse."})
      |> render_change()

      # Save lives in the bar now and persists the whole working copy, rather
      # than sitting mid-page and writing only the fields above it.
      view |> element("button[phx-click=save]") |> render_click()

      agent = Atelier.agent("conversation")
      {:ok, draft} = Atelier.definition_from_map(Atelier.draft(agent).definition)
      live_definition = Atelier.published_definition("conversation")

      assert draft.system_prompt == "You are terse."
      assert live_definition.system_prompt =~ "DevOps AI assistant"
    end

    test "a fixture is built on its own screen and lands in the list", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "asks about rollbacks",
        "messages" => %{"0" => %{"role" => "user", "content" => "how do I roll back?"}}
      })
      |> render_submit()

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/fixtures")

      assert html =~ "asks about rollbacks"
      assert html =~ "1 message(s)"
    end

    test "a fixture that cannot be saved says why", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      params = %{
        "name" => "dupe",
        "messages" => %{"0" => %{"role" => "user", "content" => "hi"}}
      }

      view |> form("form[phx-submit=fixture_save]", params) |> render_submit()

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")
      html = view |> form("form[phx-submit=fixture_save]", params) |> render_submit()

      assert html =~ "has already been taken"
    end

    test "running against a fixture records a run and shows the response", %{conn: conn} do
      agent = Atelier.agent("conversation")

      {:ok, _fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures")

      # The dialog asks for the mode every time; nothing on the fixtures screen
      # remembers one, because a fixture is an input and a mode is a claim.
      html = view |> element("button[phx-click=run_fixture]") |> render_click()
      assert html =~ "Replay"
      refute html =~ ~s|name="run_mode"|

      html = view |> form("form[phx-submit=rt_run]") |> render_submit()
      assert html =~ "Run 1 recorded"
      assert html =~ "stub response"

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/runs")
      assert html =~ "stub response"
    end

    test "a fixture from a trace opens the editor with the dialog on it, and reads against the baseline",
         %{
           conn: conn
         } do
      {trace, event} = captured_interaction(%{trace: %{kind: "chat", agent_key: "conversation"}})
      {:ok, fixture} = Atelier.fixture_from_trace(trace, event)
      agent = Atelier.agent("conversation")

      # The hand-off: the dialog is open on this fixture, against the working copy.
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/draft?fixture=#{fixture.id}")
      assert html =~ ~s|phx-submit="rt_run"|
      assert html =~ ~s|<option value="#{fixture.id}" selected|
      # Against the working copy, which is the saved draft until it is edited.
      assert html =~ ~s|<span class="ab-mono">draft</span>|

      html = view |> form("form[phx-submit=rt_run]") |> render_submit()
      assert html =~ "Run 2 recorded"

      # The runs screen, filtered by the fixture: the baseline first, the
      # input described, the trace linked.
      {:ok, view, html} =
        live(conn, "/atelier/agents/conversation/runs?fixture=#{fixture.id}")

      assert html =~ "Captured from"
      assert html =~ "trace #{String.slice(trace.id, 0, 8)}"
      assert html =~ "as captured"

      [baseline, run] = Atelier.runs(agent.id, fixture_id: fixture.id) |> Enum.sort_by(& &1.seq)
      assert baseline.target_kind == "captured"
      # The saved draft, untouched, is the working copy.
      assert run.target_kind == "draft"

      rows = view |> element("table tbody") |> render()
      assert [first | _] = Regex.scan(~r/<td class="ab-mono">\s*(\d+)/, rows)
      assert Enum.at(first, 1) == to_string(baseline.seq)

      # Compared, and downloadable as markdown.
      view
      |> element("button[phx-click=toggle_compare][phx-value-run_id='#{baseline.id}']")
      |> render_click()

      html =
        view
        |> element("button[phx-click=toggle_compare][phx-value-run_id='#{run.id}']")
        |> render_click()

      assert html =~ "Download as markdown"

      conn =
        get(conn, "/atelier/agents/conversation/runs/compare.md?a=#{baseline.id}&b=#{run.id}")

      assert conn.status == 200
      assert conn.resp_body =~ "- hi there"
      assert conn.resp_body =~ "+ stub response"

      # Forking the baseline re-runs the captured request, as a sample of it.
      view
      |> element("button[phx-click=fork][phx-value-run_id='#{baseline.id}']")
      |> render_click()

      assert [%{label: "sample 2", target_kind: "captured"}] =
               Enum.filter(Atelier.runs(agent.id), &(&1.parent_run_id == baseline.id))
    end

    test "a stubbed run offers one box per tool the agent has", %{conn: conn} do
      agent = Atelier.agent("infra_build:cost-estimator")

      {:ok, _fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks for a cost",
          input: %{"messages" => [%{"role" => "user", "content" => "how much?"}]}
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/infra_build%3Acost-estimator/fixtures")
      view |> element("button[phx-click=run_fixture]") |> render_click()

      html =
        view
        |> form("form[phx-submit=rt_run]")
        |> render_change(%{"mode" => "stubbed"})

      assert html =~ ~s|name="stubs[run_infracost]"|
      refute html =~ ~s|name="stubs"|

      # The box takes the reply as the tool would give it; a JSON reply is kept as JSON.
      html =
        view
        |> form("form[phx-submit=rt_run]")
        |> render_submit(%{
          "mode" => "stubbed",
          "stubs" => %{"run_infracost" => ~s({"monthly": 400})}
        })

      assert html =~ "Run 1 recorded"
      assert [%{mode: "stubbed"}] = Atelier.runs(agent.id)
    end

    test "a fixture can be edited, and the change shows on the list", %{conn: conn} do
      agent = Atelier.agent("conversation")

      {:ok, fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      {:ok, view, html} =
        live(conn, "/atelier/agents/conversation/fixtures/#{fixture.id}/edit")

      assert html =~ "asks about deploys"

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "asks about deploys, politely",
        "messages" => %{"0" => %{"role" => "user", "content" => "how, please?"}}
      })
      |> render_submit()

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/fixtures")
      assert html =~ "asks about deploys, politely"

      assert Atelier.fixture(fixture.id).input["messages"] == [
               %{"role" => "user", "content" => "how, please?"}
             ]
    end

    test "a fixture with no cases deletes; one with cases asks first", %{conn: conn} do
      agent = Atelier.agent("conversation")

      {:ok, fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      {:ok, _case} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "says how",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "how"}}
          ]
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      html = view |> element("button[phx-click=delete_fixture]") |> render_click()

      # Refused, with the case named, and a way through that retires it.
      assert html =~ "says how"
      assert html =~ "Retire the Cases and Delete"
      assert Atelier.fixture(fixture.id)

      html = view |> element("button[phx-click=confirm_delete_fixture]") |> render_click()
      assert html =~ "retired the cases"
      refute Atelier.fixture(fixture.id)

      assert [%{status: "retired", retired_reason: "fixture deleted"}] =
               Atelier.test_cases(agent.id, include_retired: true)
    end
  end

  describe "reviewing runs from the editor" do
    setup %{conn: conn} do
      Seed.seed()
      Atelier.Test.install_stub_runtime()
      agent = Atelier.agent("conversation")

      {:ok, _fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      {:ok, fixtures, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      run_first_fixture(fixtures)

      # Runs and comparisons read the same recorded runs, on the runs screen.
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/runs")

      %{view: view, fixtures: fixtures, agent: agent, conn: conn}
    end

    test "a run can be rated without touching its response", %{view: view, agent: agent} do
      html = view |> element("button[phx-value-rating='4']") |> render_click()

      assert html =~ "★"
      [run] = Atelier.runs(agent.id)
      assert run.rating == 4
      assert run.response["content"] == "stub response"
    end

    test "a run can be forked, and the fork is marked as one", %{view: view, agent: agent} do
      html = view |> element("button[phx-click=fork]") |> render_click()

      assert html =~ "Forked from run"
      assert html =~ "fork"

      runs = Atelier.runs(agent.id)
      assert Enum.any?(runs, & &1.parent_run_id)
    end

    test "selecting two runs shows a comparison", %{conn: conn, fixtures: fixtures, agent: agent} do
      run_first_fixture(fixtures)
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/runs")

      [first, second] = Atelier.runs(agent.id) |> Enum.map(& &1.id)

      view
      |> element("button[phx-value-run_id='#{first}'][phx-click=toggle_compare]")
      |> render_click()

      html =
        view
        |> element("button[phx-value-run_id='#{second}'][phx-click=toggle_compare]")
        |> render_click()

      assert html =~ "Comparing"
      # Same definition, same fixture — the comparison should say so rather than
      # presenting two samples as though one caused the other.
      assert html =~ "spread of samples"
    end

    test "a comparison of two different definitions names the field that moved", %{
      conn: conn,
      agent: agent
    } do
      # Screens are separate mounts, so an edit reaches a run through the draft
      # rather than through shared memory: change it, save it, then run. That is
      # the rule the actions bar makes visible — edits are yours until you save.
      {:ok, draft, _html} = live(conn, "/atelier/agents/conversation/draft")
      draft |> form("form[phx-change=change]", %{"system_prompt" => "Terse."}) |> render_change()
      draft |> element("button[phx-click=save]") |> render_click()

      {:ok, fixtures, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      run_first_fixture(fixtures)
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/runs")

      [first, second] = Atelier.runs(agent.id) |> Enum.map(& &1.id)

      view
      |> element("button[phx-value-run_id='#{first}'][phx-click=toggle_compare]")
      |> render_click()

      html =
        view
        |> element("button[phx-value-run_id='#{second}'][phx-click=toggle_compare]")
        |> render_click()

      assert html =~ "Comparing"
      refute html =~ "spread of samples"
      assert html =~ "system"
    end
  end

  describe "the tool catalog" do
    setup do
      Seed.seed()
      :ok
    end

    test "lists every tool, each a link to its own page", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools")

      assert html =~ "run_infracost"
      assert html =~ ~s|href="/atelier/agents/tools/run_infracost"|

      # A tool name is navigation, so it is a link. It used to be a button that
      # revealed a panel below the fold, which read as a click that did nothing.
      refute html =~ ~s|phx-click="select"|
    end

    test "the list does not need a sideways scroll to be read", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools")

      # The five-column table is gone. What replaced it truncates rather than
      # widening the page — a page that scrolls sideways has hidden a column and
      # not said which.
      refute html =~ "<table"
      assert html =~ "ab-clamp"
    end

    test "one tool's page shows what backs it", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools/run_infracost")

      assert html =~ "Atelier.TestTools.RunInfracost"
      assert html =~ "Takes"
      assert html =~ "Returns"
    end

    test "a tool nobody has heard of says so rather than erroring", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools/nope")

      assert html =~ "No contract by that name"
    end

    test "marks a side-effecting tool as never invoked rather than as safe", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools")

      assert html =~ "never invoked"
    end

    test "offers a scaffold for a contract nothing implements", %{conn: conn} do
      {:ok, contract} =
        Atelier.upsert_tool(%{
          name: "not_written_yet",
          description: "Nobody has written this.",
          input_schema: %{"type" => "object", "properties" => %{"path" => %{"type" => "string"}}}
        })

      {:ok, _live, html} = live(conn, "/atelier/agents/tools/#{contract.name}")

      assert html =~ "Implementation stub"
      assert html =~ "defmodule MyApp.Tools.NotWrittenYet"
      assert html =~ "#   path (string)"
    end

    test "the list offers a new tool, and the form says what it cannot do", %{conn: conn} do
      {:ok, _live, list} = live(conn, "/atelier/agents/tools")

      # An action at the top, not a button buried in a paragraph explaining what
      # a contract is.
      assert list =~ ~s|href="/atelier/agents/tools/new"|
      assert list =~ "New tool"

      {:ok, _live, html} = live(conn, "/atelier/agents/tools/new")

      assert html =~ "Create the tool"
      # The form describes a tool; it cannot write behaviour, and it says so.
      assert html =~ "cannot write behaviour"
    end

    test "the new-tool form starts empty, whatever was looked at before", %{conn: conn} do
      # The bug this replaces: starting a new contract left the previously
      # selected tool's panel rendered under the blank form, so a new contract
      # looked like it had loaded somebody else's.
      {:ok, _live, _} = live(conn, "/atelier/agents/tools/code_scan")
      {:ok, _live, html} = live(conn, "/atelier/agents/tools/new")

      refute html =~ "code_scan"
      refute html =~ "Edit contract"
      assert html =~ "No arguments"
    end

    test "authoring a contract creates it, flagged as unimplemented", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/new")
      view |> element("button[phx-click=add_input]") |> render_click()

      view
      |> form("form[phx-submit=save_contract]", %{
        "name" => "check_dns",
        "description" => "Resolves a hostname.",
        "inputs" => %{
          "0" => %{
            "name" => "host",
            "type" => "string",
            "required" => "true",
            "description" => "the hostname to resolve"
          }
        },
        "output_type" => "string",
        "output_description" => "The addresses it resolved to."
      })
      |> render_submit()

      # Saving lands on the tool it just made, rather than leaving you on a form
      # wondering whether it took.
      assert_redirect(view, "/atelier/agents/tools/check_dns")

      contract = Atelier.tool("check_dns")
      assert contract.status == "awaiting_implementation"

      # The schema the model is shown is derived from the arguments, so there is
      # one thing to keep right rather than two.
      assert contract.input_schema["required"] == ["host"]
      assert contract.input_schema["properties"]["host"]["type"] == "string"

      assert contract.input_schema["properties"]["host"]["description"] ==
               "the hostname to resolve"
    end

    test "a tool records what it gives back, which contracts never used to", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/new")

      # Fields only apply to an object result, so the type has to be chosen
      # before there is anywhere to put them.
      view
      |> form("form[phx-change=contract_change]", %{"output_type" => "object"})
      |> render_change()

      view |> element("button[phx-click=add_output_field]") |> render_click()

      view
      |> form("form[phx-submit=save_contract]", %{
        "name" => "check_dns",
        "output_type" => "object",
        "output_description" => "What the lookup found.",
        "output_fields" => %{
          "0" => %{
            "name" => "addresses",
            "type" => "array",
            "description" => "resolved addresses"
          }
        }
      })
      |> render_submit()

      output = Atelier.tool("check_dns").output

      assert output["type"] == "object"
      assert output["description"] == "What the lookup found."
      assert [%{"name" => "addresses", "type" => "array"}] = output["fields"]
    end

    test "a bad tool name is refused in the model's terms", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/new")

      html =
        view
        |> form("form[phx-submit=save_contract]", %{"name" => "Check DNS"})
        |> render_submit()

      assert html =~ "as the model will see it"
    end

    test "editing an existing contract writes a new version", %{conn: conn} do
      # Editing loads what is there rather than starting blank: a contract you
      # have to retype to change one field is one people change by not changing it.
      {:ok, view, html} = live(conn, "/atelier/agents/tools/code_scan/edit")

      assert html =~ ~s|value="code_scan"|
      assert html =~ ~s|value="path"|

      view
      |> form("form[phx-submit=save_contract]", %{
        "name" => "code_scan",
        "description" => "Reworded."
      })
      |> render_submit()

      assert Atelier.tool("code_scan").version == 2
      assert length(Atelier.tool_versions("code_scan")) == 2

      # The arguments came along rather than being lost by omission.
      assert Atelier.tool("code_scan").input_schema["properties"]["path"]
    end

    test "a tool is tested with fixtures and cases, the same way an agent is", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools/code_scan")

      # The tool's page points at its testing screens rather than carrying a
      # one-line case form of its own; the sub-nav says the same three words.
      assert html =~ ~s|href="/atelier/agents/tools/code_scan/fixtures"|
      assert html =~ ~s|href="/atelier/agents/tools/code_scan/cases"|
      assert html =~ "Test cases"

      # A fixture is the arguments, one field per declared variable — left
      # blank here, which is how a case about a missing argument is written.
      {:ok, view, html} = live(conn, "/atelier/agents/tools/code_scan/fixtures/new")
      assert html =~ ~s|name="arguments[path]"|

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "no path",
        "arguments" => %{"path" => ""}
      })
      |> render_submit()

      [fixture] = Atelier.fixtures(Atelier.Subject.tool("code_scan"))
      assert fixture.input["arguments"] == %{}

      # A case is that fixture plus an expectation the tool tiers offer.
      {:ok, view, html} = live(conn, "/atelier/agents/tools/code_scan/cases/new")
      assert html =~ "the contract rejects the arguments"

      view
      |> form("form[phx-submit=case_save]", %{
        "name" => "requires a path",
        "fixture_id" => fixture.id,
        "test_class" => "schema",
        "expectations" => %{"0" => %{"kind" => "rejects", "value" => ""}}
      })
      |> render_submit()

      assert [%{subject: "tool", tool_name: "code_scan", test_class: "schema"}] =
               Atelier.tool_cases("code_scan")

      # Run through the same dialog an agent's cases use.
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/code_scan/cases")
      view |> element("button[phx-click=run_all]") |> render_click()
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()

      assert html =~ "1/1 passed"
      assert html =~ "tool_schema/rejects"

      # And the run is a run: on the tool's Runs screen, against the contract.
      {:ok, _view, html} = live(conn, "/atelier/agents/tools/code_scan/runs")
      assert html =~ "contract v1"

      assert [%{subject: "tool", mode: "schema"}] =
               Atelier.runs(Atelier.Subject.tool("code_scan"))
    end

    test "a tool fixture runs on its own and can be promoted to a case", %{conn: conn} do
      {:ok, fixture} =
        Atelier.create_fixture(Atelier.Subject.tool("code_scan"), %{
          name: "a real path",
          input: %{"arguments" => %{"path" => "/tmp/repo"}}
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/tools/code_scan/fixtures")
      html = view |> element("button[phx-click=run_fixture]") |> render_click()

      # Tool modes, not agent modes.
      assert html =~ "Check the contract only"
      refute html =~ "tools stubbed"

      html = view |> form("form[phx-submit=rt_run]", %{"mode" => "schema"}) |> render_submit()
      assert html =~ "Run 1 recorded"

      [run] = Atelier.runs(Atelier.Subject.tool("code_scan"))
      assert run.fixture_id == fixture.id
      assert run.status == "completed"

      {:ok, view, _html} = live(conn, "/atelier/agents/tools/code_scan/runs")
      view |> element("button[phx-click=promote]") |> render_click()

      {:ok, view, html} =
        live(conn, "/atelier/agents/tools/code_scan/cases/new?from_run=#{run.id}")

      assert html =~ "From run 1"

      view
      |> form("form[phx-submit=case_save]", %{
        "name" => "accepts a real path",
        "expectations" => %{"0" => %{"kind" => "accepts", "value" => ""}}
      })
      |> render_submit()

      assert [%{origin: "promoted", fixture_id: fixture_id}] = Atelier.tool_cases("code_scan")
      assert fixture_id == fixture.id
    end

    test "shows which agents use a tool", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools")

      assert html =~ "infra_build:cost-estimator"
    end
  end

  describe "the tool catalog API" do
    setup do
      Seed.seed()
      :ok
    end

    test "serves the catalog as JSON", %{conn: conn} do
      body = conn |> get("/atelier/agents/api/tools") |> json_response(200)

      names = Enum.map(body["tools"], & &1["name"])
      assert "run_infracost" in names
      assert body["format_version"] == Atelier.definition_format_version()
    end

    test "a tool carries its implementation and whether it may be invoked", %{conn: conn} do
      body = conn |> get("/atelier/agents/api/tools/run_opentofu") |> json_response(200)

      assert body["implementation"] =~ "RunOpentofu"
      refute body["invocable"]
    end

    test "an unknown tool is a 404, not an empty object", %{conn: conn} do
      assert conn |> get("/atelier/agents/api/tools/nope") |> json_response(404)
    end
  end

  describe "the MCP endpoint" do
    setup do
      Seed.seed()
      :ok
    end

    test "answers tools/list in the shape a client expects", %{conn: conn} do
      body =
        conn
        |> post("/atelier/agents/mcp", %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "tools/list"
        })
        |> json_response(200)

      assert body["id"] == 1
      names = Enum.map(body["result"]["tools"], & &1["name"])
      assert "run_infracost" in names
      assert Enum.all?(body["result"]["tools"], &Map.has_key?(&1, "inputSchema"))
    end

    test "declares its capabilities on initialize", %{conn: conn} do
      body =
        conn
        |> post("/atelier/agents/mcp", %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize"
        })
        |> json_response(200)

      assert body["result"]["serverInfo"]["name"] == "atelier"
      assert body["result"]["capabilities"]["tools"]
    end

    test "refuses tools/call, because executing a tool is not a catalog's job", %{conn: conn} do
      body =
        conn
        |> post("/atelier/agents/mcp", %{
          "jsonrpc" => "2.0",
          "id" => 2,
          "method" => "tools/call"
        })
        |> json_response(200)

      assert body["error"]["code"] == -32_601
      assert body["error"]["message"] =~ "agent runtime"
    end

    test "an unknown method is a JSON-RPC error, not a crash", %{conn: conn} do
      body =
        conn
        |> post("/atelier/agents/mcp", %{"jsonrpc" => "2.0", "id" => 3, "method" => "nope"})
        |> json_response(200)

      assert body["error"]["code"] == -32_601
    end
  end

  describe "chain traces" do
    setup do
      Seed.seed()
      with_chain_host()
      Atelier.Test.install_stub_runtime(content: "step done")

      chain = Atelier.chain("infra_build")

      # The context the host would supply for a real build, so every step runs.
      input = %{
        "messages" => [%{"role" => "user", "content" => "Build it"}],
        "context" => %{"workdir" => "/tmp/infra-build/test", "plan_json" => "{}"}
      }

      {:ok, run} = Atelier.run_chain(chain, input, approve: true)
      assert run.status == "completed"

      [_first, second | _] = Atelier.chain_step_runs(run)

      {trace, _} =
        Atelier.Test.captured_interaction(%{
          trace: %{
            kind: "infra_build:Terraform Generator",
            agent_key: "infra_build:terraform-generator",
            chain_run_id: run.id,
            step_run_id: second.id,
            step_position: 2,
            step_name: "Terraform Generator"
          }
        })

      %{run: run, trace: trace}
    end

    test "every chain's runs are listed with the chain's name and the run", %{
      conn: conn,
      run: run
    } do
      {:ok, _view, html} = live(conn, "/atelier/agents/chains/traces")

      assert html =~ "Infrastructure build"
      assert html =~ ~s|href="/atelier/agents/chains/infra_build/traces/#{run.id}"|
      assert html =~ "5/5"

      # Reachable from the chains index.
      {:ok, _view, html} = live(conn, "/atelier/agents/chains")
      assert html =~ ~s|href="/atelier/agents/chains/traces"|
    end

    test "the list filters by status and mode, and says so in the url", %{conn: conn, run: run} do
      {:ok, view, html} = live(conn, "/atelier/agents/chains/infra_build/traces")
      assert html =~ "1 runs"

      # A status the run does not have empties the list, and says which.
      view
      |> element("form[phx-change=filter]")
      |> render_change(%{"status" => "error", "mode" => "", "chain" => ""})

      assert render(view) =~ "No chain run matches"

      assert_patch(
        view,
        "/atelier/agents/chains/infra_build/traces?by=started&dir=desc&status=error"
      )

      # Clearing brings it back, and the filter lives in the url either way.
      view |> element("button[phx-click=clear_filters]") |> render_click()
      assert render(view) =~ run.id

      {:ok, _view, html} =
        live(conn, "/atelier/agents/chains/infra_build/traces?mode=integration")

      refute html =~ run.id
    end

    test "the list sorts by a column, and turns it around on a second click", %{conn: conn} do
      {:ok, view, html} = live(conn, "/atelier/agents/chains/infra_build/traces")

      # Newest first without being asked.
      assert html =~ "Started ↓"

      view |> element("button[phx-click=sort][phx-value-by=duration]") |> render_click()
      assert_patch(view, "/atelier/agents/chains/infra_build/traces?by=duration&dir=desc")
      assert render(view) =~ "Duration ↓"

      view |> element("button[phx-click=sort][phx-value-by=duration]") |> render_click()
      assert_patch(view, "/atelier/agents/chains/infra_build/traces?by=duration&dir=asc")
      assert render(view) =~ "Duration ↑"

      # A column nobody can sort by is refused rather than passed to the query.
      {:ok, _view, html} = live(conn, "/atelier/agents/chains/traces?by=nonsense")
      assert html =~ "Started ↓"
    end

    test "the cross-chain list filters by chain", %{conn: conn, run: run} do
      {:ok, view, html} = live(conn, "/atelier/agents/chains/traces")
      assert html =~ run.id
      assert html =~ ~s|name="chain"|

      view
      |> element("form[phx-change=filter]")
      |> render_change(%{"chain" => "infra_build", "status" => "", "mode" => ""})

      assert render(view) =~ run.id

      {:ok, _chain, _draft} =
        Atelier.create_chain(
          %{key: "other", steps: [%{"agent_key" => "conversation"}]},
          Atelier.actor("ryan", permissions: [:draft])
        )

      {:ok, _view, html} = live(conn, "/atelier/agents/chains/traces?chain=other")
      refute html =~ run.id
    end

    test "a chain's own traces sit in its nav", %{conn: conn, run: run} do
      {:ok, _view, html} = live(conn, "/atelier/agents/chains/infra_build/traces")

      assert html =~
               ~s|href="/atelier/agents/chains/infra_build/traces" class="ab-nav-item is-active"|

      assert html =~ ~s|href="/atelier/agents/chains/infra_build/traces/#{run.id}"|
      refute html =~ "<th>Chain</th>"
    end

    test "a run reads step by step, with the hand-offs and each step's trace", %{
      conn: conn,
      run: run,
      trace: trace
    } do
      {:ok, _view, html} = live(conn, "/atelier/agents/chains/infra_build/traces/#{run.id}")

      assert html =~ "Step 1"
      assert html =~ "Generate Infrastructure List"
      assert html =~ "Step 5"
      assert html =~ "Ensure Data Safety"
      assert html =~ "step done"
      assert html =~ "Received"
      assert html =~ "Build it"
      assert html =~ "every answer so far"

      # The step's trace, one click away, under the step's own agent.
      assert html =~
               ~s|href="/atelier/agents/infra_build%3Aterraform-generator/traces/#{trace.id}"|

      assert html =~ "attempt 1"
    end

    test "a run of another chain, or no run, is refused with words", %{conn: conn, run: run} do
      {:ok, _view, html} =
        live(conn, "/atelier/agents/chains/infra_build/traces/#{Ecto.UUID.generate()}")

      assert html =~ "No such run of this chain"

      {:ok, _chain, _draft} =
        Atelier.create_chain(
          %{key: "other", steps: [%{"agent_key" => "conversation"}]},
          Atelier.actor("ryan", permissions: [:draft])
        )

      {:ok, _view, html} = live(conn, "/atelier/agents/chains/other/traces/#{run.id}")
      assert html =~ "No such run of this chain"
    end
  end

  describe "the chain view" do
    setup do
      Seed.seed()
      with_chain_host()
      :ok
    end

    test "shows the steps in run order with their pins", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/chains/infra_build")

      assert html =~ "Steps, in run order"
      assert html =~ "infra_build:generate-infrastructure-list"
      assert html =~ "v1"
      assert html =~ "Publishing a step&#39;s agent does not"
    end

    test "flags a step whose agent has moved on since the chain pinned it", %{conn: conn} do
      key = "infra_build:generate-infrastructure-list"
      agent = Atelier.agent(key)
      definition = Atelier.published_definition(key)

      v2 =
        Atelier.Test.version(agent, %{definition | system_prompt: "New."}, status: "published")

      Atelier.Test.make_live(agent, v2)

      {:ok, _live, html} = live(conn, "/atelier/agents/chains/infra_build")

      assert html =~ "agent is on v2"
    end

    # Opening a draft from the chain page lands on the draft's own screen,
    # the way an agent's does.
    defp open_chain_draft(conn) do
      {:ok, view, _html} = live(conn, "/atelier/agents/chains/infra_build")

      assert {:error, {:live_redirect, %{to: "/atelier/agents/chains/infra_build/draft"}}} =
               view |> element("button", "Open Draft") |> render_click()

      {:ok, draft, html} = live(conn, "/atelier/agents/chains/infra_build/draft")
      {draft, html}
    end

    test "the live page shows the chain and only reads; the draft is its own screen", %{
      conn: conn
    } do
      {:ok, view, html} = live(conn, "/atelier/agents/chains/infra_build")
      refute has_element?(view, "button[phx-click=move]")
      refute html =~ "Open Change Request"

      {draft, html} = open_chain_draft(conn)
      assert has_element?(draft, "button[phx-click=move]")
      assert html =~ "Open Change Request"
      assert html =~ ~s|class="ab-nav-item is-active"|

      # Back on the chain page, the draft is a link, in the nav and the header.
      {:ok, _view, html} = live(conn, "/atelier/agents/chains/infra_build")
      assert html =~ ~s|href="/atelier/agents/chains/infra_build/draft"|
      assert html =~ "v2, open"
    end

    test "reordering edits the draft rather than publishing", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)

      draft
      |> element("button[phx-click=move][phx-value-position='2'][phx-value-direction=up]")
      |> render_click()

      # The live version did not move; the draft did.
      assert Atelier.chain_version("infra_build").version == 1
      chain = Atelier.chain("infra_build")
      saved = Atelier.chain_draft(chain)
      assert saved.status == "draft"
      assert hd(saved.steps)["agent_key"] == "infra_build:terraform-generator"
    end

    test "moving the first step up does nothing rather than erroring", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)

      draft
      |> element("button[phx-click=move][phx-value-position='1'][phx-value-direction=up]")
      |> render_click()

      saved = Atelier.chain_draft(Atelier.chain("infra_build"))
      assert hd(saved.steps)["agent_key"] == "infra_build:generate-infrastructure-list"
    end

    test "a step is added to and removed from the draft", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)
      draft |> element("button", "Add a step…") |> render_click()

      html =
        draft
        |> form("form[phx-submit=add_step]", %{"agent_key" => "conversation", "name" => "Say hi"})
        |> render_submit()

      assert html =~ "Added conversation to the draft"
      saved = Atelier.chain_draft(Atelier.chain("infra_build"))
      last = List.last(saved.steps)
      assert last["agent_key"] == "conversation"
      assert last["name"] == "Say hi"
      # Pinned to the agent's live version at the moment it was added.
      assert last["agent_version"] == 1

      draft
      |> element("button[phx-click=remove_step][phx-value-position='#{last["position"]}']")
      |> render_click()

      saved = Atelier.chain_draft(Atelier.chain("infra_build"))
      refute Enum.any?(saved.steps, &(&1["agent_key"] == "conversation"))
    end

    test "a step's settings are edited in a dialog and saved to the draft", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)

      html =
        draft |> element("button[phx-click=edit_step][phx-value-position='4']") |> render_click()

      # Verify offers what the host implements, each with a sentence.
      assert html =~ ~s|<select name="verify">|
      assert html =~ "plan — the plan step produced a usable OpenTofu plan"
      assert html =~ "terraform — the HCL validates"

      draft
      |> form("form[phx-submit=save_step]", %{
        "position" => "4",
        "name" => "Plan it",
        "pin" => "live",
        "handoff" => "last_message",
        "gate" => "approval",
        "verify" => "plan",
        "repair_max" => "3",
        "repair_step" => "Terraform Generator",
        "context" => "workdir"
      })
      |> render_submit()

      step = Atelier.chain_draft(Atelier.chain("infra_build")).steps |> Enum.at(3)
      assert step["name"] == "Plan it"
      assert step["agent_version"] == nil
      assert step["handoff"] == "last_message"
      assert step["gate"] == "approval"
      assert step["verify"] == "plan"
      assert step["repair"] == %{"max" => 3, "step" => "Terraform Generator"}
      assert step["context"] == ["workdir"]
    end

    test "the draft becomes a change request, reviewed on the chain's own screen", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)

      draft
      |> element("button[phx-click=move][phx-value-position='2'][phx-value-direction=up]")
      |> render_click()

      draft |> element("button", "Open Change Request") |> render_click()

      html =
        draft
        |> form("form[phx-submit=propose]", %{"title" => "Generate before listing"})
        |> render_submit()

      assert html =~ "Somebody else has to approve it"
      assert html =~ "Review Change Request"

      chain = Atelier.chain("infra_build")
      [cr] = Atelier.change_requests_for(Atelier.Subject.chain(chain))
      assert cr.subject == "chain"
      assert cr.status == "open"

      {:ok, _review, html} = live(conn, "/atelier/agents/chains/infra_build/changes/#{cr.id}")
      assert html =~ "Generate before listing"
      assert html =~ "steps reordered"
      assert html =~ "This chain has no required test cases"
    end

    test "discarding the draft returns to the chain", %{conn: conn} do
      {draft, _html} = open_chain_draft(conn)

      assert {:error, {:live_redirect, %{to: "/atelier/agents/chains/infra_build"}}} =
               draft |> element("button", "Discard Draft") |> render_click()

      assert Atelier.chain_draft(Atelier.chain("infra_build")) == nil
    end

    test "says so when no chain is adopted under that key", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/chains/nope")

      assert html =~ "No chain under"
    end
  end

  describe "test cases" do
    setup %{conn: conn} do
      Seed.seed()
      Atelier.Test.install_stub_runtime()
      agent = Atelier.agent("conversation")

      {:ok, fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      %{agent: agent, fixture: fixture, conn: conn}
    end

    test "explains what a case is before there are any", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/cases")

      assert html =~ "No cases yet"
      assert html =~ "from a fixture and an expected output"
    end

    test "a case is authored from a fixture and an expected output, with no run", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/cases/new")

      assert html =~ "asks about deploys"
      assert html =~ "Expected output"

      view
      |> form("form[phx-submit=case_save]", %{
        "name" => "mentions rollbacks",
        "fixture_id" => fixture.id,
        "test_class" => "replay",
        "expectations" => %{"0" => %{"kind" => "contains", "value" => "rollback"}},
        "samples" => "3",
        "pass_threshold" => "2",
        "required" => "true"
      })
      |> render_submit()

      assert [test_case] = Atelier.test_cases(agent.id)
      assert test_case.name == "mentions rollbacks"
      assert test_case.fixture_id == fixture.id
      assert test_case.test_class == "replay"
      assert test_case.samples == 3 and test_case.pass_threshold == 2 and test_case.required

      assert [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "rollback"}}] =
               test_case.assertions

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/cases")
      assert html =~ "mentions rollbacks"
      assert html =~ "required"
    end

    test "a case can be edited, and what it asserted comes back as rows", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, test_case} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "says how",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "how"}},
            %{"tier" => "structural", "kind" => "no_error", "config" => %{}}
          ]
        })

      {:ok, view, html} =
        live(conn, "/atelier/agents/conversation/cases/#{test_case.id}/edit")

      # The friendly row for the one it can say, the rest under advanced.
      assert html =~ ~s|value="how"|
      assert html =~ "no_error"

      view
      |> form("form[phx-submit=case_save]", %{
        "name" => "says how, exactly",
        "fixture_id" => fixture.id,
        "test_class" => "stubbed",
        "expectations" => %{"0" => %{"kind" => "equals", "value" => "how"}}
      })
      |> render_submit()

      updated = Atelier.test_case(test_case.id)
      assert updated.name == "says how, exactly"
      assert Enum.any?(updated.assertions, &(&1["kind"] == "equals"))
      assert Enum.any?(updated.assertions, &(&1["kind"] == "no_error"))
    end

    test "a run can be promoted into a case, writing the assertion beside the answer", %{
      conn: conn,
      agent: agent
    } do
      {:ok, fixtures, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      run_first_fixture(fixtures)

      {:ok, runs, _html} = live(conn, "/atelier/agents/conversation/runs")
      runs |> element("button[phx-click=promote]") |> render_click()

      [run] = Atelier.runs(agent.id)

      {:ok, view, html} =
        live(conn, "/atelier/agents/conversation/cases/new?from_run=#{run.id}")

      # The answer is on the page while you say what mattered about it; nothing
      # was saved yet.
      assert html =~ "From run 1"
      assert html =~ "stub response"
      assert Atelier.test_cases(agent.id) == []

      view
      |> form("form[phx-submit=case_save]", %{
        "name" => "keeps saying stub",
        "expectations" => %{"0" => %{"kind" => "contains", "value" => "stub"}}
      })
      |> render_submit()

      assert [%{origin: "promoted", fixture_id: fixture_id, test_class: "replay"}] =
               Atelier.test_cases(agent.id)

      assert fixture_id == run.fixture_id
    end

    test "a selection runs as a partial suite, all of them as the suite", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      for name <- ["one", "two"] do
        {:ok, _} =
          Atelier.create_test_case(%{
            agent_id: agent.id,
            name: name,
            fixture_id: fixture.id,
            assertions: [
              %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "stub"}}
            ]
          })
      end

      [one, _two] = Atelier.test_cases(agent.id)

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/cases")
      view |> element("input[phx-value-id='#{one.id}']") |> render_click()
      view |> element("button[phx-click=run_selected]") |> render_click()
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()

      assert html =~ "1/1 passed"
      assert html =~ "partial"

      view |> element("button[phx-click=rt_close]", "Close") |> render_click()
      view |> element("button[phx-click=run_all]") |> render_click()
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()

      assert html =~ "2/2 passed"

      [full, partial] = Atelier.test_runs(agent.id)
      assert partial.partial and partial.total == 1
      refute full.partial
    end

    test "a case can be retired with a reason, and quarantined and released", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, test_case} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "flaky",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "stub"}}
          ]
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/cases")

      view |> element("button[phx-click=start_quarantine]") |> render_click()

      html =
        view
        |> form("form[phx-submit=quarantine_case]", %{"reason" => "flips daily"})
        |> render_submit()

      assert html =~ "quarantined"
      assert Atelier.test_case(test_case.id).quarantine_reason == "flips daily"

      html = view |> element("button[phx-click=release_case]") |> render_click()
      refute html =~ "ab-pill warn\">quarantined"

      view |> element("button[phx-click=start_retire]") |> render_click()

      html =
        view
        |> form("form[phx-submit=retire_case]", %{"reason" => "no longer relevant"})
        |> render_submit()

      refute html =~ "<strong>flaky</strong>"
      assert html =~ "No cases yet"
      assert Atelier.test_case(test_case.id).status == "retired"
    end

    test "running the suite from the draft editor shows a result per case with its reason", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, _} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "mentions something absent",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "absent"}}
          ]
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      html = view |> element("button[phx-click=open_run_tests]") |> render_click()

      # Against the working copy on the page, which is what you came to ask about.
      assert html =~ "draft"

      html = view |> form("form[phx-submit=rt_run]") |> render_submit()

      assert html =~ "did not contain"
      assert html =~ "0/1 passed"
    end

    test "a required failing case says the draft cannot be published", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, _} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "must mention absent",
          fixture_id: fixture.id,
          required: true,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "absent"}}
          ]
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      view |> element("button[phx-click=open_run_tests]") |> render_click()
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()

      assert html =~ "required failing"
      assert html =~ "cannot publish"
    end

    test "unsaved edits are run as they are, and the run says so", %{conn: conn, agent: agent} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      view
      |> form("form[phx-change=change]", %{"system_prompt" => "Terse, unsaved."})
      |> render_change()

      view |> element("button[phx-click=open_run_tests]") |> render_click()
      view |> element("button[phx-click=rt_tab][phx-value-tab=fixture]") |> render_click()
      [fixture] = Atelier.fixtures(agent.id)

      html =
        view
        |> form("form[phx-submit=rt_run]", %{"fixture_id" => fixture.id, "mode" => "replay"})
        |> render_submit()

      assert html =~ "Run 1 recorded"

      [run] = Atelier.runs(agent.id)
      assert run.target_kind == "working"
      assert run.request["system"] =~ "Terse, unsaved."
    end

    test "the live version and a frozen version can be run without opening a draft", %{
      conn: conn,
      agent: agent,
      fixture: fixture
    } do
      {:ok, _} =
        Atelier.create_test_case(%{
          agent_id: agent.id,
          name: "says stub",
          fixture_id: fixture.id,
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "stub"}}
          ]
        })

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation")
      html = view |> element("button[phx-click=open_run_tests]") |> render_click()
      assert html =~ "v1"
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()
      assert html =~ "1/1 passed"

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/versions/1")
      view |> element("button[phx-click=open_run_tests]") |> render_click()
      html = view |> form("form[phx-submit=rt_run]") |> render_submit()
      assert html =~ "1/1 passed"

      assert [
               %{target_kind: "version", target_ref: "1"},
               %{target_kind: "version", target_ref: "1"}
             ] =
               Atelier.test_runs(agent.id)

      refute Atelier.draft(Atelier.agent("conversation"))
    end
  end

  describe "the review surface" do
    setup %{conn: conn} do
      Seed.seed()
      Atelier.Test.install_stub_runtime()

      agent = Atelier.agent("conversation")
      live_definition = Atelier.published_definition(agent.key)
      {:ok, draft} = Atelier.open_draft(agent, @author)

      {:ok, _} =
        Atelier.save_draft(draft, %{live_definition | system_prompt: "Terse."}, @author)

      agent = Atelier.agent(agent.key)

      {:ok, cr} =
        Atelier.propose(
          agent,
          Atelier.actor("ryan", permissions: [:view, :draft, :approve, :publish]),
          %{title: "Make it terse"}
        )

      %{conn: conn, agent: agent, cr: cr}
    end

    test "shows what changes, what it reaches, and what is blocking", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      assert html =~ "What changes"
      assert html =~ "system_prompt"
      assert html =~ "Terse."
      assert html =~ "What it reaches"
      assert html =~ "nobody has approved it yet"
    end

    test "every section of the diff is shown, not only named", %{conn: conn, agent: agent} do
      # A second edit on top of the setup's: a tool, and a context variable the
      # prompt would read.
      actor = Atelier.actor("ryan", permissions: [:view, :draft, :approve, :publish])
      draft = Atelier.draft(agent)
      {:ok, definition} = Atelier.draft_definition(agent)

      {:ok, _} =
        Atelier.save_draft(
          draft,
          %{
            definition
            | tools: definition.tools ++ ["run_infracost"],
              context_variables: [
                %{
                  "name" => "workdir",
                  "description" => "The run's working directory on disk.",
                  "required" => true
                }
              ]
          },
          actor
        )

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      # The variable, in full — its name, that it is required, and what it is.
      assert html =~ "Context variables"
      assert html =~ "workdir"
      assert html =~ "The run&#39;s working directory on disk."
      assert html =~ "required"

      # And the tool that came with it.
      assert html =~ "Tools"
      assert html =~ "run_infracost"
    end

    test "the prompt reads as a diff, with the whole prompt behind a disclosure", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      assert html =~ "ab-diff-ins"
      assert html =~ "Terse."
      assert html =~ "ab-diff-del"
      assert html =~ "lines"
      assert html =~ "Full prompt as proposed"
      assert html =~ "Full prompt as live"
    end

    test "a long unchanged stretch is collapsed rather than scrolled past", %{
      conn: conn,
      agent: agent
    } do
      actor = Atelier.actor("ryan", permissions: [:view, :draft, :approve, :publish])
      draft = Atelier.draft(agent)
      live_prompt = Atelier.published_definition(agent.key).system_prompt
      {:ok, definition} = Atelier.draft_definition(agent)

      # The live prompt, kept, with one line appended: everything before the
      # change is unchanged, and most of it is not worth reading.
      {:ok, _} =
        Atelier.save_draft(
          draft,
          %{definition | system_prompt: live_prompt <> "\nAnd one more line."},
          actor
        )

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      assert html =~ "unchanged lines"
      assert html =~ "And one more line."

      # The whole prompt is still one disclosure away.
      assert html =~ "Full prompt as proposed"
    end

    test "says nothing is blocking on tests when there are no required cases", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      # An absence surfaced, rather than a silent pass.
      assert html =~ "no required test cases"
    end

    test "the author sees no Approve and is told why", %{} do
      # The request in this setup was opened by "ryan", so open one as another
      # person — which means withdrawing theirs, since a proposed draft cannot
      # be discarded out from under its request.
      agent = Atelier.agent("conversation")
      ryan = Atelier.actor("ryan", permissions: [:view, :draft, :approve])
      [existing] = Atelier.change_requests_for(Atelier.Subject.agent(agent))
      {:ok, _} = Atelier.withdraw(existing, ryan)
      {:ok, _} = Atelier.discard_draft(agent, ryan)

      # The page's actor has to be the request's author for the author gate
      # to apply, so the request is opened under the actor the request goes as.
      actor =
        Atelier.actor("someone",
          name: "someone@example.com",
          permissions: [:view, :draft, :approve, :publish]
        )

      {:ok, draft} = Atelier.open_draft(Atelier.agent("conversation"), actor)
      live_definition = Atelier.published_definition("conversation")
      {:ok, _} = Atelier.save_draft(draft, %{live_definition | system_prompt: "Mine."}, actor)
      {:ok, cr} = Atelier.propose(Atelier.agent("conversation"), actor, %{title: "Mine"})

      conn = build_conn() |> as_actor(actor)
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/changes/#{cr.id}")

      refute has_element?(view, "button[phx-click=approve]")
      assert html =~ "somebody else has to approve it"
      # The author may withdraw, and may break glass, and that is all.
      assert has_element?(view, "button[phx-click=withdraw]")
      assert has_element?(view, "button[phx-click=toggle_break_glass]")
      refute has_element?(view, "button[phx-click=toggle_request_changes]")
    end

    test "a person approves under their own name", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/changes")

      html = view |> element("button[phx-click=approve]") |> render_click()

      assert html =~ "Approved."

      # The point of requiring a person: the trail names one. The suite's
      # default actor is named "Developer", and that is what the trail says.
      assert html =~ "Developer"

      # Approve gives way to Publish once the approval is in and nothing else
      # blocks; break glass has nothing left to break.
      refute has_element?(view, "button[phx-click=approve]")
      assert html =~ "you approved this"
      assert has_element?(view, "button[phx-click=publish]")
      refute has_element?(view, "button[phx-click=toggle_break_glass]")

      html = view |> element("button[phx-click=publish]") |> render_click()
      assert html =~ "Published."
      assert html =~ ~s|class="ab-pill ok">published|
      refute has_element?(view, "button[phx-click=publish]")
      refute has_element?(view, "button[phx-click=withdraw]")
    end

    test "publish is not offered while something blocks it", %{conn: conn} do
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/changes")

      refute has_element?(view, "button[phx-click=publish]")
      assert html =~ "nobody has approved it yet"
    end

    test "a reviewer sends a request back, and it stops being open", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/changes")
      view |> element("button[phx-click=toggle_request_changes]") |> render_click()

      html =
        view
        |> form("form[phx-submit=request_changes]", %{"comment" => "Keep the greeting."})
        |> render_submit()

      assert html =~ "Sent back to the author"
      assert html =~ "Changes were requested"
      assert html =~ "Keep the greeting."
      refute has_element?(view, "button[phx-click=approve]")
    end

    test "an approved request whose draft then moved does not show as approved", %{
      conn: conn,
      agent: agent
    } do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/changes")
      view |> element("button[phx-click=approve]") |> render_click()

      # The draft moves under the request.
      actor = Atelier.actor("ryan", permissions: [:view, :draft, :approve, :publish])
      draft = Atelier.draft(agent)
      {:ok, definition} = Atelier.draft_definition(agent)
      {:ok, _} = Atelier.save_draft(draft, %{definition | system_prompt: "Terser."}, actor)

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/changes")

      # The chip tells the truth, and the screen says what to do about it.
      refute html =~ ~r/ab-pill ok">\s*approved/
      assert html =~ "no longer apply"
      assert html =~ "Approving again is"
    end

    test "withdrawing settles the request", %{conn: conn} do
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/changes")
      assert html =~ ~r/>\s*(Selected|Review)\s*</

      html = view |> element("button[phx-click=withdraw]") |> render_click()

      assert html =~ "Withdrawn."
      assert html =~ "This request was withdrawn"
      refute has_element?(view, "button[phx-click=approve]")
      refute has_element?(view, "button[phx-click=toggle_break_glass]")

      # Nothing left to review: a settled request is viewed.
      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/changes")
      assert html =~ ~r/>\s*Selected\s*</
      refute html =~ ~r/>\s*Review\s*</

      {:ok, _view, html} = live(conn, "/atelier/agents/conversation/changes/nope")
      assert html =~ ~r/>\s*(View|Selected)\s*</
    end

    test "break-glass is offered but demands a reason", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/changes")

      html = view |> element("button[phx-click=toggle_break_glass]") |> render_click()

      assert html =~ "For an incident, not for a hurry"
      assert html =~ "Why this cannot wait"
    end

    test "the trail records what happened", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/changes")

      assert html =~ "Trail"
      assert html =~ "opened"
      assert html =~ "ryan"
    end
  end

  describe "proposing from the editor" do
    setup do
      Seed.seed()
      Atelier.Test.install_stub_runtime()
      :ok
    end

    test "the editor offers a change request, not a publish button", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      html = render(view)

      # The editor offers proposing as an action; the panel itself opens on click.
      assert html =~ "Open a Change Request"
      refute html =~ ">Publish<"

      html = view |> element("button[phx-click=toggle_propose]") |> render_click()

      assert html =~ "Open a change request"
      assert html =~ "no direct publish"
      refute html =~ ">Publish<"
    end

    test "the draft cannot be discarded while a request proposes it", %{conn: conn} do
      # The draft this reader holds, proposed by this reader: discarding would
      # delete the version row the request names.
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      view |> element("button[phx-click=toggle_propose]") |> render_click()

      view
      |> form("form[phx-submit=propose]", %{"title" => "Something"})
      |> render_submit()

      html = view |> element("button[phx-click=discard]") |> render_click()

      assert html =~ "A change request proposes this draft"
      assert html =~ "Withdraw it first"
      assert Atelier.draft(Atelier.agent("conversation")) != nil
    end

    test "unsaved edits are saved into the draft as the request opens", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      # Edited on the page — by a person, or by the assistant — and not saved.
      view
      |> element("form[phx-change=change]")
      |> render_change(%{"system_prompt" => "You are terse. {{workdir}}"})

      view |> element("button[phx-click=toggle_propose]") |> render_click()

      html =
        view
        |> form("form[phx-submit=propose]", %{"title" => "Terse"})
        |> render_submit()

      assert html =~ "Opened a change request"

      agent = Atelier.agent("conversation")
      [cr] = Atelier.change_requests_for(Atelier.Subject.agent(agent))
      assert cr.candidate_version_id == agent.draft_version_id

      # The request proposes the edit, not the draft as it stood before it.
      diff = Atelier.review_diff(cr)
      refute diff["identical"]
      assert diff["system_prompt"]["to"] =~ "You are terse."
    end
  end

  # A LiveView page without the client bundle renders perfectly and does
  # nothing. Every `phx-click` is inert, and the failure is silent because the
  # markup is correct — the page simply never connects.
  #
  # `Phoenix.LiveViewTest` drives the LiveView process directly and never loads
  # a browser, so every other test in this file passed while the whole UI was
  # dead in practice. That is exactly how it shipped once, so it is asserted
  # here against the rendered document rather than trusted.
  describe "the page can actually be used" do
    test "and tracks the bundle, so a reconnect after a deploy reloads", %{conn: conn} do
      html = conn |> get("/atelier/agents") |> html_response(200)

      # Without phx-track-static a client that reconnects after a deploy keeps a
      # bundle the server has moved on from, and the breakage looks like anything
      # except a caching problem.
      assert html =~ ~r/<script[^>]+phx-track-static/
    end

    test "and carries the CSRF token the socket connects with", %{conn: conn} do
      html = conn |> get("/atelier/agents") |> html_response(200)

      assert html =~ ~s(name="csrf-token")
    end

    test "the bundle path is configurable, because a host may put assets elsewhere", %{conn: conn} do
      previous = Application.fetch_env(:atelier, :live_socket_js)

      on_exit(fn ->
        # `put_env(..., nil)` is not "unset" — it leaves a key holding nil, which
        # is a different thing to `get_env/3` and leaked a scriptless page into
        # whichever test ran next. Ordering made it look flaky.
        case previous do
          {:ok, value} -> Application.put_env(:atelier, :live_socket_js, value)
          :error -> Application.delete_env(:atelier, :live_socket_js)
        end
      end)

      Application.put_env(:atelier, :live_socket_js, "/assets/css/app.css")

      html = conn |> get("/atelier/agents") |> html_response(200)

      assert html =~ ~s(src="/assets/css/app.css")
    end

    test "and a host that configures it to nil still gets a working page", %{conn: conn} do
      on_exit(fn -> Application.delete_env(:atelier, :live_socket_js) end)
      Application.put_env(:atelier, :live_socket_js, nil)

      html = conn |> get("/atelier/agents") |> html_response(200)

      assert html =~ ~s(src="/assets/js/app.js")
    end
  end

  describe "an agent whose prompt the host assembles at runtime" do
    # `dashboard_chat` is listed, fully editable, and read by nothing:
    # the host composes its prompt at runtime from live data.
    # You can draft, run, get approval and publish, and production never changes.
    # The adapter has always stamped a metadata flag saying so; nothing read it.
    setup do
      Seed.seed()
      :ok
    end

    test "says so on the agent page, before anybody spends a review cycle", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/dashboard_chat")

      assert html =~ "Edits here do not reach production"
    end

    test "and again on the draft editor, where the mistake would be made", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/dashboard_chat/draft")

      assert html =~ "Edits here do not reach production"
    end

    test "an ordinary agent says nothing of the kind", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation")

      refute html =~ "Edits here do not reach production"
    end
  end

  describe "the workspace's nav" do
    setup do
      Seed.seed()
      :ok
    end

    test "an agent's screens are reachable from every one of them", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      # Draft is linked once there is one to link to; the others are about the
      # agent over time and are always there.
      html = render(view)

      for path <- ~w(draft fixtures cases runs changes versions) do
        assert html =~ ~s|href="/atelier/agents/conversation/#{path}"|
      end
    end

    test "with no draft open, the nav offers to start one instead", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation")

      refute html =~ ~s|href="/atelier/agents/conversation/draft" class="ab-nav-item|
      assert html =~ ~s|href="/atelier/agents/conversation/fixtures"|
    end

    test "the draft is separated from what is merely about the agent", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/draft")

      # A draft is a prompt, a model and a set of tools. Fixtures, runs, changes
      # and versions are the agent over time, and were siblings of the draft only
      # because the nav was one flat list.
      assert html =~ "testing"
      assert html =~ "history"

      refute html =~ ~s|href="/atelier/agents/conversation/model"|
      refute html =~ ~s|href="/atelier/agents/conversation/tools"|
    end

    test "the screen you are on is the one marked active", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/runs")

      assert html =~
               ~s|href="/atelier/agents/conversation/runs" class="ab-nav-item is-active"|

      refute html =~
               ~s|href="/atelier/agents/conversation/draft" class="ab-nav-item is-active"|
    end

    test "what changed is beside the nav, not at the bottom of the page", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      html =
        view
        |> form("form[phx-change=change]", %{"system_prompt" => "Terse."})
        |> render_change()

      # Inside the fixed column rather than the scrolling panel: the point is to
      # watch what you are changing while you change it.
      assert html =~ ~r|<aside class="ab-side">.*ab-changed.*system_prompt.*</aside>|s
    end

    test "the actions bar shows only what applies", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")
      html = render(view)

      # Holding it: save, run tests, propose, discard — and nothing about taking over.
      assert html =~ "phx-click=\"save\""
      assert html =~ "phx-click=\"open_run_tests\""
      assert html =~ "phx-click=\"discard\""
      refute html =~ "take_over"
      refute html =~ "Open a draft"
    end

    test "somebody else's draft offers a take-over and no save", %{conn: conn} do
      agent = Atelier.agent("conversation")
      other = Atelier.actor("someone-else", permissions: [:view, :draft])
      {:ok, _draft} = Atelier.open_draft(agent, other)

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/draft")

      assert html =~ "take_over"
      refute html =~ "phx-click=\"save\""
      refute html =~ "phx-click=\"discard\""
    end
  end

  describe "declaring context variables" do
    setup %{conn: conn} do
      Seed.seed()

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      %{view: view}
    end

    test "says there are none rather than showing an empty list", %{view: view} do
      assert render(view) =~ "None declared"
    end

    test "declaring one shows it as the prompt would reference it", %{view: view} do
      html =
        view |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      assert html =~ "{{tenant}}"
      refute html =~ "None declared"
    end

    test "the same name twice is refused rather than duplicated", %{view: view} do
      view |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      html =
        view |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      assert html =~ "already declared"
    end

    test "its attributes are editable, and saving keeps them", %{view: view} do
      view |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      view
      |> form("form[phx-change=change_context]", %{
        "vars" => %{
          "0" => %{
            "type" => "string",
            "required" => "true",
            "default" => "",
            "description" => "which customer",
            "source" => "the conversation"
          }
        }
      })
      |> render_change()

      view |> element("button[phx-click=save]") |> render_click()

      agent = Atelier.agent("conversation")
      {:ok, draft} = Atelier.definition_from_map(Atelier.draft(agent).definition)

      assert [variable] = draft.context_variables
      assert variable.name == "tenant"
      assert variable.required
      assert variable.description == "which customer"
      assert variable.source == "the conversation"
    end

    test "removing one takes it back out of the definition", %{view: view} do
      view |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      html =
        view
        |> element("button[phx-click=remove_context_var][phx-value-name=tenant]")
        |> render_click()

      assert html =~ "None declared"
    end
  end

  describe "building a fixture" do
    setup do
      Seed.seed()
      :ok
    end

    test "a fixture is more than one message", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      html = view |> element("button[phx-click=msg_add][phx-value-role=user]") |> render_click()

      assert html =~ ~s|name="messages[0][content]"|
      assert html =~ ~s|name="messages[1][content]"|
    end

    test "a whole conversation is saved, in the order it was written", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")
      view |> element("button[phx-click=msg_add][phx-value-role=user]") |> render_click()

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "a conversation",
        "messages" => %{
          "0" => %{"role" => "user", "content" => "first"},
          "1" => %{"role" => "assistant", "content" => "second"}
        }
      })
      |> render_submit()

      agent = Atelier.agent("conversation")
      [fixture] = Atelier.fixtures(agent.id)

      assert [
               %{"role" => "user", "content" => "first"},
               %{"role" => "assistant", "content" => "second"}
             ] =
               fixture.input["messages"]
    end

    test "an empty message is dropped rather than sent as a blank turn", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")
      view |> element("button[phx-click=msg_add][phx-value-role=user]") |> render_click()

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "one real turn",
        "messages" => %{
          "0" => %{"role" => "user", "content" => "real"},
          "1" => %{"role" => "user", "content" => "   "}
        }
      })
      |> render_submit()

      agent = Atelier.agent("conversation")
      [fixture] = Atelier.fixtures(agent.id)

      assert length(fixture.input["messages"]) == 1
    end

    test "a captured conversation is edited whole: parts as text, calls and results as fields", %{
      conn: conn
    } do
      agent = Atelier.agent("infra_build:cost-estimator")

      {:ok, fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "captured",
          source: "trace",
          input: %{
            "messages" => [
              %{
                "role" => "user",
                "status" => "complete",
                "content" => [%{"type" => "text", "content" => "estimate it"}]
              },
              %{
                "role" => "assistant",
                "status" => "complete",
                "content" => [],
                "tool_calls" => [
                  %{
                    "call_id" => "call-1",
                    "name" => "run_infracost",
                    "type" => "function",
                    "status" => "complete",
                    "display_text" => "Run infracost",
                    "arguments" => %{"path" => "/tmp/x"}
                  }
                ]
              },
              %{
                "role" => "tool",
                "content" => nil,
                "tool_results" => [
                  %{
                    "tool_call_id" => "call-1",
                    "name" => "run_infracost",
                    "type" => "function",
                    "is_error" => false,
                    "content" => [%{"type" => "text", "content" => "120 USD"}]
                  }
                ]
              }
            ]
          }
        })

      {:ok, view, html} =
        live(conn, "/atelier/agents/infra_build%3Acost-estimator/fixtures/#{fixture.id}/edit")

      # Parts flattened to text; the call and its result as fields, not JSON.
      assert html =~ "estimate it"
      assert html =~ ~s|name="messages[1][tool_calls][0][arguments][path]"|
      assert html =~ ~s|value="/tmp/x"|
      assert html =~ ~s|name="messages[2][tool_results][0][content]"|
      assert html =~ "120 USD"
      refute html =~ "(JSON)"

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "captured, edited",
        "messages" => %{
          "0" => %{"role" => "user", "content" => "estimate it, please"},
          "1" => %{
            "role" => "assistant",
            "content" => "",
            "tool_calls" => %{
              "0" => %{
                "name" => "run_infracost",
                "call_id" => "call-1",
                "arguments" => %{"path" => "/tmp/y"}
              }
            }
          },
          "2" => %{
            "role" => "tool",
            "tool_results" => %{
              "0" => %{
                "tool_call_id" => "call-1",
                "name" => "run_infracost",
                "content" => "120 USD",
                "is_error" => "false"
              }
            }
          }
        }
      })
      |> render_submit()

      [user, assistant, tool] = Atelier.fixture(fixture.id).input["messages"]
      assert user["content"] == "estimate it, please"
      # Edited where edited, and kept where the form had no field.
      assert [%{"arguments" => %{"path" => "/tmp/y"}, "display_text" => "Run infracost"}] =
               assistant["tool_calls"]

      assert assistant["status"] == "complete"

      assert [%{"tool_call_id" => "call-1", "content" => "120 USD", "is_error" => false}] =
               tool["tool_results"]
    end

    test "todos and metadata are rows, saved as the state a middleware reads", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      view |> element("button[phx-click=todo_add]") |> render_click()
      view |> element("button[phx-click=meta_add]") |> render_click()
      html = view |> element("button[phx-click=meta_add]") |> render_click()
      assert html =~ ~s|name="todos[0][content]"|
      assert html =~ ~s|name="metadata[0][key]"|
      refute html =~ "(JSON)"

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "with state",
        "messages" => %{"0" => %{"role" => "user", "content" => "go"}},
        "todos" => %{"0" => %{"content" => "check the plan", "status" => "in_progress"}},
        "metadata" => %{
          "0" => %{"key" => "conversation_title", "value" => "Deploys"},
          "1" => %{"key" => "retries", "value" => "2"}
        }
      })
      |> render_submit()

      agent = Atelier.agent("conversation")
      [fixture] = Atelier.fixtures(agent.id)

      assert fixture.input["todos"] == [
               %{"content" => "check the plan", "status" => "in_progress"}
             ]

      assert fixture.input["metadata"] == %{"conversation_title" => "Deploys", "retries" => 2}
    end

    test "says so when the agent declares no context variables", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      assert html =~ "declares no context variables"
    end

    test "offers a labelled field per declared variable, with its help", %{conn: conn} do
      {:ok, draft, _html} = live(conn, "/atelier/agents/conversation/draft")
      draft |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()

      draft
      |> form("form[phx-change=change_context]", %{
        "vars" => %{
          "0" => %{
            "type" => "string",
            "required" => "true",
            "default" => "",
            "description" => "which customer",
            "source" => "the conversation"
          }
        }
      })
      |> render_change()

      draft |> element("button[phx-click=save]") |> render_click()

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      refute html =~ "declares no context variables"
      assert html =~ ~s|name="context[tenant]"|
      assert html =~ "which customer"
      assert html =~ "the conversation"
      assert html =~ "required"
    end

    test "context values are saved with the messages", %{conn: conn} do
      {:ok, draft, _html} = live(conn, "/atelier/agents/conversation/draft")
      draft |> form("form[phx-submit=add_context_var]", %{"name" => "tenant"}) |> render_submit()
      draft |> element("button[phx-click=save]") |> render_click()

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      view
      |> form("form[phx-submit=fixture_save]", %{
        "name" => "with everything",
        "messages" => %{"0" => %{"role" => "user", "content" => "hello"}},
        "context" => %{"tenant" => "acme"}
      })
      |> render_submit()

      agent = Atelier.agent("conversation")
      [fixture] = Atelier.fixtures(agent.id)

      assert fixture.input["context"] == %{"tenant" => "acme"}
      assert [%{"content" => "hello"}] = fixture.input["messages"]

      # Not tools. Which tools an agent offers is the agent's business, and a
      # fixture that named its own would test the fixture author's memory of the
      # agent rather than the agent.
      refute Map.has_key?(fixture.input, "tools")
    end

    test "shows the agent's tools with their contracts, each a link", %{conn: conn} do
      agent = Atelier.agent("conversation")
      live_definition = Atelier.published_definition("conversation")
      {:ok, draft} = Atelier.open_draft(agent, @author)

      {:ok, _} =
        Atelier.save_draft(draft, %{live_definition | tools: ["code_scan"]}, @author)

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      # Not a picker — which tools an agent offers is the agent's business.
      refute html =~ "fixture_toggle_tool"

      # The contract itself, so you can see what the tool takes without leaving
      # the page you are building an input on.
      assert html =~ "code_scan"
      assert html =~ "Takes"
      assert html =~ "Returns"
      assert html =~ "Absolute path to the repository root"

      # And the name goes straight to the tool.
      assert html =~ ~s|href="/atelier/agents/tools/code_scan"|
    end

    test "says so plainly when the agent offers no tools", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/fixtures/new")

      assert html =~ "This agent offers no tools"
    end
  end

  describe "the chain index" do
    setup do
      Seed.seed()
      :ok
    end

    test "lists chains, so one is reachable without knowing its key", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/chains")

      assert html =~ ~s|href="/atelier/agents/chains/infra_build"|
    end

    test "a new chain starts as a draft with one step", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/chains")
      view |> element("button", "New chain") |> render_click()

      assert {:error, {:live_redirect, %{to: "/atelier/agents/chains/release_notes"}}} =
               view
               |> form("form[phx-submit=create]", %{
                 "key" => "release_notes",
                 "name" => "Release notes",
                 "description" => "Commits in, notes out.",
                 "agent_key" => "conversation",
                 "step_name" => "Draft the notes"
               })
               |> render_submit()

      chain = Atelier.chain("release_notes")
      assert chain.name == "Release notes"
      assert chain.active_version_id == nil

      assert [%{"agent_key" => "conversation", "name" => "Draft the notes"}] =
               Atelier.chain_draft(chain).steps

      {:ok, _view, html} = live(conn, "/atelier/agents/chains/release_notes")
      assert html =~ "never published"
      assert html =~ ~s|href="/atelier/agents/chains/release_notes/draft"|

      {:ok, _view, html} = live(conn, "/atelier/agents/chains/release_notes/draft")
      assert html =~ "Open Change Request"
      assert html =~ "Draft the notes"
    end

    test "a key that is taken, or not a key, is refused with words", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/chains")
      view |> element("button", "New chain") |> render_click()

      html =
        view
        |> form("form[phx-submit=create]", %{
          "key" => "infra_build",
          "agent_key" => "conversation"
        })
        |> render_submit()

      assert html =~ "already exists"
    end
  end

  describe "the tool form keeps what you typed" do
    setup do
      Seed.seed()
      :ok
    end

    test "adding an argument does not wipe the name", %{conn: conn} do
      # The bug: every scalar input rendered its value from the contract, which
      # for a new tool is nil — so any re-render reset it. You typed a name,
      # added an argument, and the name vanished.
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/new")

      view
      |> form("form[phx-change=contract_change]", %{
        "name" => "check_dns",
        "description" => "Resolves a hostname."
      })
      |> render_change()

      html = view |> element("button[phx-click=add_input]") |> render_click()

      assert html =~ ~s|value="check_dns"|
      assert html =~ "Resolves a hostname."
    end

    test "switching the result type keeps the arguments already written", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/atelier/agents/tools/new")
      view |> element("button[phx-click=add_input]") |> render_click()

      view
      |> form("form[phx-change=contract_change]", %{
        "name" => "check_dns",
        "inputs" => %{"0" => %{"name" => "host", "type" => "string"}},
        "output_type" => "object"
      })
      |> render_change()

      html = render(view)

      assert html =~ ~s|value="host"|
      assert html =~ ~s|value="check_dns"|
      # An object result is the only one with fields to add.
      assert html =~ "add_output_field"
    end

    test "a tool nothing implements is not accused of mismatching", %{conn: conn} do
      # There is no code to disagree with the contract. Saying "the code does not
      # match" about code that does not exist sends the reader looking for a bug
      # instead of writing the tool.
      {:ok, _} =
        Atelier.upsert_tool(%{
          name: "not_written_yet",
          inputs: [%{"name" => "path", "type" => "string", "required" => true}],
          output: %{"type" => "string", "description" => "Something."}
        })

      {:ok, _live, html} = live(conn, "/atelier/agents/tools/not_written_yet")

      refute html =~ "The code does not match"
      assert html =~ "no implementation"
      assert html =~ "Implementation stub"
    end

    test "the edit form arrives filled in", %{conn: conn} do
      {:ok, _live, html} = live(conn, "/atelier/agents/tools/code_scan/edit")

      assert html =~ ~s|value="code_scan"|
      assert html =~ ~s|value="path"|
      assert html =~ "Scan a local code repository"
      # A tool cannot be renamed — an agent version naming the old one is
      # entitled to still mean what it meant.
      assert html =~ ~s|readonly|
    end
  end

  describe "the draft is prompt, model and tools" do
    setup %{conn: conn} do
      Seed.seed()

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      %{view: view}
    end

    test "the model is one line, not a form", %{view: view} do
      html = render(view)

      # "Grok (grok-3)" — the provider as a person would say it, the model as it
      # is actually spelled.
      assert html =~ "Grok (grok-3)"

      # No permanent form: the prompt keeps the page.
      refute html =~ ~s|name="provider"|
      refute html =~ ~s|name="temperature"|
    end

    test "changing it happens in a modal and lands in the draft", %{view: view} do
      html = view |> element("button[phx-value-which=model]") |> render_click()

      assert html =~ ~s|name="provider"|

      html =
        view
        |> form("form[phx-change=change_model]", %{"provider" => "anthropic", "model" => "claude"})
        |> render_change()

      assert html =~ "Anthropic (claude)"
    end

    test "selected tools are links to the tool, and nothing else", %{view: view} do
      view |> element("button[phx-value-which=tools]") |> render_click()
      view |> element("input[phx-value-name='code_scan']") |> render_click()
      html = view |> element("button[phx-click=close_modal]", "Done") |> render_click()

      # Only what is selected, and the name goes to the tool.
      assert html =~ ~s|href="/atelier/agents/tools/code_scan"|
      refute html =~ ~s|href="/atelier/agents/tools/run_infracost"|

      # The catalog is in the modal, not on the page.
      refute html =~ "phx-value-name=\"run_infracost\""
    end

    test "saving keeps all three, from the one button", %{view: view} do
      view |> element("button[phx-value-which=tools]") |> render_click()
      view |> element("input[phx-value-name='code_scan']") |> render_click()
      view |> element("button[phx-click=close_modal]", "Done") |> render_click()

      view
      |> form("form[phx-change=change]", %{"system_prompt" => "Terse."})
      |> render_change()

      view |> element("button[phx-value-which=model]") |> render_click()

      view
      |> form("form[phx-change=change_model]", %{"provider" => "anthropic"})
      |> render_change()

      view |> element("button[phx-click=close_modal]", "Done") |> render_click()

      view |> element("button[phx-click=save]") |> render_click()

      agent = Atelier.agent("conversation")
      {:ok, draft} = Atelier.definition_from_map(Atelier.draft(agent).definition)

      # One draft, one save, all three facets.
      assert draft.system_prompt == "Terse."
      assert draft.tools == ["code_scan"]
      assert draft.model["provider"] == "anthropic"
    end

    test "an agent with no tools says none rather than showing an empty row", %{view: view} do
      assert render(view) =~ "none"
    end
  end

  describe "the middleware facet" do
    setup %{conn: conn} do
      Seed.seed()
      Atelier.seed_middleware_contracts()

      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/draft")

      %{view: view}
    end

    test "is one line on the draft, beside the model and the tools", %{view: view} do
      html = render(view)

      assert html =~ "Middleware"
      assert html =~ "Summarization"

      # The catalog lives in the modal; the page shows what this agent runs.
      refute html =~ "toggle_middleware"
    end

    test "the modal lists the catalog with this agent's stack ticked", %{view: view} do
      html = view |> element("button[phx-value-which=middleware]") |> render_click()

      assert html =~ "toggle_middleware"
      assert html =~ "Summarization"
      # Order matters, and the modal says so rather than leaving it to be guessed.
      assert html =~ "before_model"
    end

    test "an entry toggles off and saves", %{view: view} do
      view |> element("button[phx-value-which=middleware]") |> render_click()
      view |> element("input[phx-value-name='Summarization']") |> render_click()
      view |> element("button[phx-click=close_modal]", "Done") |> render_click()
      view |> element("button[phx-click=save]") |> render_click()

      agent = Atelier.agent("conversation")
      {:ok, draft} = Atelier.definition_from_map(Atelier.draft(agent).definition)

      refute "Summarization" in Atelier.middleware_names(draft.middleware)
    end

    test "order can be changed, because order is behaviour", %{view: view} do
      view |> element("button[phx-value-which=middleware]") |> render_click()

      agent = Atelier.agent("conversation")
      {:ok, before} = Atelier.definition_from_map(Atelier.draft(agent).definition)
      [_first, second | _] = Atelier.middleware_names(before.middleware)

      view
      |> element("button[phx-value-name='#{second}'][phx-value-direction=up]")
      |> render_click()

      view |> element("button[phx-click=close_modal]", "Done") |> render_click()
      view |> element("button[phx-click=save]") |> render_click()

      {:ok, after_move} =
        Atelier.definition_from_map(Atelier.draft(agent).definition)

      assert Atelier.middleware_names(after_move.middleware) |> List.first() == second
    end
  end

  describe "the run mode picker and the transcript" do
    setup %{conn: conn} do
      Seed.seed()
      Atelier.Test.install_stub_runtime()

      agent = Atelier.agent("conversation")

      {:ok, _fixture} =
        Atelier.create_fixture(%{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        })

      %{conn: conn, agent: agent}
    end

    test "offers the three modes in the run dialog, defaulting to replay", %{conn: conn} do
      {:ok, view, html} = live(conn, "/atelier/agents/conversation/fixtures")

      # Not on the fixtures screen itself: a mode belongs to the run, or to a case.
      refute html =~ "tools stubbed"

      html = view |> element("button[phx-click=run_fixture]") |> render_click()

      assert html =~ "Replay"
      assert html =~ "tools stubbed"
      assert html =~ "tools for real"
      assert html =~ "cheapest way to see what a prompt does"
    end

    test "integration is not offered without the permission", %{conn: conn} do
      # A radio you can select and then be refused for is a worse way to say no.
      conn = as_actor(conn, Atelier.actor("ryan", permissions: [:view, :draft]))
      {:ok, view, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      html = view |> element("button[phx-click=run_fixture]") |> render_click()

      assert html =~ ~r/<input[^>]+value="integration"[^>]*disabled/
      assert html =~ "execute permission"
    end

    test "a run records its mode and can be read turn by turn", %{conn: conn, agent: agent} do
      {:ok, fixtures, _html} = live(conn, "/atelier/agents/conversation/fixtures")
      run_first_fixture(fixtures)

      [run] = Atelier.runs(agent.id)
      assert run.execution["mode"] == "replay"
      assert run.mode == "replay"

      {:ok, runs, _html} = live(conn, "/atelier/agents/conversation/runs")
      html = runs |> element("button[phx-click=show_run]") |> render_click()

      # The whole run, in order — "why did it do that" is answered in the turns
      # rather than in the last message, which is all the table has room for.
      assert html =~ "Transcript"
      assert html =~ "Turn 1"
      assert html =~ "stub response"
    end
  end
end

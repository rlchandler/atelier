defmodule Atelier.TracesScreenTest do
  @moduledoc """
  The trace screens, under each agent: the agent-scoped index is canonical,
  the cross-agent index is for incidents, and every correlation value is a
  link where the host says it leads. The host's two adapters — where a value
  links to, and which tool calls wrote files — are played by modules here.
  """

  use Atelier.ConnCase, async: false
  use Atelier.Test.ObservabilityCase

  import Phoenix.LiveViewTest

  alias Atelier.Test.Seed

  # Where a correlation value leads, in the host the suite pretends to be.
  defmodule Links do
    @behaviour Atelier.Correlation.Links

    @impl true
    def href(:conversation_id, id) when is_binary(id), do: "/conversations/#{id}"
    def href(:oban_job_id, id), do: "/observability/jobs/#{id}"
    def href(_field, _value), do: nil
  end

  # Which tool writes files, and where the builder may read them back.
  defmodule Files do
    @behaviour Atelier.Files

    def root, do: Path.join(System.tmp_dir!(), "atelier-trace-files")

    @impl true
    def written("write_terraform_file", arguments, result) do
      path = result_path(result) || arguments["file_path"]

      if is_binary(path) and path != "",
        do: [%{path: path, content: arguments["terraform_code"]}],
        else: []
    end

    def written(_tool, _arguments, _result), do: []

    @impl true
    def read(path) do
      full = Path.expand(path)
      root = Path.expand(root())

      if full == root or String.starts_with?(full, root <> "/"),
        do: File.read(full),
        else: {:error, :denied}
    end

    defp result_path(%{"path" => path}) when is_binary(path), do: path

    defp result_path(result) when is_binary(result) do
      case Jason.decode(result) do
        {:ok, decoded} -> result_path(decoded)
        _ -> nil
      end
    end

    defp result_path(_result), do: nil
  end

  setup do
    Seed.seed()

    for {key, module} <- [correlation_links: Links, files: Files] do
      previous = Application.get_env(:atelier, key)
      Application.put_env(:atelier, key, module)
      on_exit(fn -> Application.put_env(:atelier, key, previous) end)
    end

    :ok
  end

  describe "an agent's traces" do
    test "the canonical screen shows that agent's traces and nothing else", %{conn: conn} do
      {mine, _} = captured_interaction(%{trace: %{kind: "chat", agent_key: "conversation"}})

      {_other, _} =
        captured_interaction(%{
          trace: %{kind: "infra_build:Cost Estimator", agent_key: "infra_build:cost-estimator"}
        })

      {:ok, live, html} = live(conn, "/atelier/agents/conversation/traces")

      assert html =~ "What this agent did"
      rows = live |> element("tbody#traces") |> render()
      assert rows =~ ~s|href="/atelier/agents/conversation/traces/#{mine.id}"|
      refute rows =~ "Cost Estimator"
      # The agent is already known here, so the row does not repeat it as a
      # "kind" — that column said the same thing twice.
      refute rows =~ "<th>Kind"

      # In the nav, beside the agent's fixtures, cases, and runs.
      assert html =~ ~s|href="/atelier/agents/conversation/traces" class="ab-nav-item is-active"|
      assert html =~ ~s|href="/atelier/agents/conversation/fixtures"|
    end

    test "the infra-build step's traces live under its key", %{conn: conn} do
      {trace, _} =
        captured_interaction(%{
          trace: %{
            kind: "infra_build:Terraform Generator",
            agent_key: "infra_build:terraform-generator"
          }
        })

      {:ok, live, html} = live(conn, "/atelier/agents/infra_build%3Aterraform-generator/traces")
      rows = live |> element("tbody#traces") |> render()

      assert html =~ "Terraform Generator"

      assert rows =~
               ~s|href="/atelier/agents/infra_build%3Aterraform-generator/traces/#{trace.id}"|
    end

    test "a trace opened under the wrong agent is sent to its own", %{conn: conn} do
      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, "/atelier/agents/infra_build%3Aterraform-generator/traces/#{trace.id}")

      assert to == "/atelier/agents/conversation/traces/#{trace.id}"
    end
  end

  describe "the cross-agent index" do
    test "filters by agent", %{conn: conn} do
      {mine, _} = captured_interaction(%{trace: %{kind: "chat", agent_key: "conversation"}})

      {other, _} =
        captured_interaction(%{
          trace: %{kind: "infra_build:Cost Estimator", agent_key: "infra_build:cost-estimator"}
        })

      {:ok, live, html} = live(conn, "/atelier/agents/traces")
      assert html =~ ~s|name="agent_key"|

      live
      |> element("form[phx-change=filter]")
      |> render_change(%{"agent_key" => "conversation"})

      rows = live |> element("tbody#traces") |> render()

      assert rows =~ mine.id
      refute rows =~ other.id
      assert_patch(live, "/atelier/agents/traces?agent_key=conversation")
    end

    test "lists every trace, links each to its agent, and says when capture is off", %{conn: conn} do
      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})

      {:ok, _live, html} = live(conn, "/atelier/agents/traces")

      assert html =~ trace.kind
      assert html =~ ~s|href="/atelier/agents/conversation/traces"|
      assert html =~ ~s|href="/atelier/agents/traces/#{trace.id}"|

      {:ok, _live, html} = live(build_conn(), "/atelier/agents/traces?kind=nothing")

      assert html =~ "No traces match"
      assert html =~ "Capture is currently"
    end

    test "correlation filters come from the declaration and compose", %{conn: conn} do
      run_id = Ecto.UUID.generate()
      project_id = Ecto.UUID.generate()
      captured_interaction(%{trace: %{kind: "matching", run_id: run_id, project_id: project_id}})
      captured_interaction(%{trace: %{kind: "other", run_id: run_id}})

      {:ok, live, html} = live(conn, "/atelier/agents/traces")
      assert html =~ "Run"
      assert html =~ "Conversation"

      # Click a run value to filter; the other trace shares the run and stays.
      [first | _] = Atelier.traces(filter: [run_id: run_id])

      live
      |> element("tr#trace-#{first.id} button[phx-click=add_filter][phx-value-key=run_id]")
      |> render_click()

      rows = live |> element("tbody#traces") |> render()
      assert rows =~ "matching" and rows =~ "other"

      {:ok, live, _html} =
        live(conn, "/atelier/agents/traces?run_id=#{run_id}&project_id=#{project_id}")

      rows = live |> element("tbody#traces") |> render()
      assert rows =~ "matching"
      refute rows =~ "other"

      # A chip removes just its own filter.
      live
      |> element("button[phx-click=remove_filter][phx-value-key=project_id]")
      |> render_click()

      rows = live |> element("tbody#traces") |> render()
      assert rows =~ "other"
    end

    test "a job id is a link to the host's job page, a conversation to its page", %{conn: conn} do
      conversation_id = Ecto.UUID.generate()
      captured_interaction(%{trace: %{oban_job_id: 42, conversation_id: conversation_id}})

      {:ok, _live, html} = live(conn, "/atelier/agents/traces")

      assert html =~ ~s|href="/observability/jobs/42"|
      assert html =~ ~s|href="/conversations/#{conversation_id}"|
    end
  end

  describe "a trace" do
    test "renders the timeline, causally ordered, with its request", %{conn: conn} do
      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})

      insert_event(trace.id, 2, "tool_call", %{
        "call_id" => "c1",
        "name" => "search_projects",
        "arguments" => %{"q" => "check"}
      })

      insert_event(trace.id, 3, "llm_interaction", %{
        "request" => %{"provider" => "grok", "model" => "grok-4.3"},
        "response" => %{
          "content" => "looking that up",
          "tool_calls" => [%{"call_id" => "c1", "name" => "search_projects"}]
        }
      })

      insert_event(trace.id, 4, "tool_result", %{
        "call_id" => "c1",
        "name" => "search_projects",
        "result" => "found three"
      })

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")

      assert html =~ "Turn 1"
      assert html =~ "hi there"
      assert html =~ "search_projects"
      assert html =~ "found three"
      assert html =~ "Export JSON"

      # The turn that requested the tool precedes it, whatever the seq says.
      turn = :binary.match(html, "Turn 2") |> elem(0)
      tool = :binary.match(html, "search_projects") |> elem(0)
      assert turn < tool
    end

    test "flags shed events and a pending tool", %{conn: conn} do
      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})

      Atelier.Test.insert_trace_event(trace.id, 2, "tool_call", %{
        "call_id" => "c9",
        "name" => "hangs"
      })

      insert_event(trace.id, 3, "llm_interaction", %{
        "request" => %{},
        "response" => %{
          "content" => "",
          "tool_calls" => [%{"call_id" => "c9", "name" => "hangs"}]
        }
      })

      :ok =
        Atelier.TestRepo.query!("UPDATE atelier_traces SET dropped_count = 5 WHERE id = $1", [
          Ecto.UUID.dump!(trace.id)
        ]) && :ok

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")

      assert html =~ "5 events were shed"
      assert html =~ "pending"
      assert html =~ "No result captured"
    end

    test "a captured turn opens the new-fixture form pre-filled, and saves nothing on its own", %{
      conn: conn
    } do
      {trace, event} = captured_interaction(%{trace: %{agent_key: "conversation"}})
      agent = Atelier.agent("conversation")

      {:ok, live, html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
      refute html =~ "Experiment on this"

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element("button[phx-click=make_fixture]") |> render_click()

      # The hand-off carries the turn, not a saved row: a captured input is a
      # draft of a fixture until somebody has read it.
      assert to == "/atelier/agents/conversation/fixtures/new?from_event=#{event.id}"
      assert Atelier.fixtures(agent.id) == []

      {:ok, _form, html} = live(conn, to)
      assert html =~ "hello"
    end

    test "a trace for no adopted agent shows on the cross-agent screen with no fixture button", %{
      conn: conn
    } do
      {trace, _} = captured_interaction(%{trace: %{kind: "blueprint"}})

      {:ok, _live, html} = live(conn, "/atelier/agents/traces/#{trace.id}")

      assert html =~ "blueprint"
      refute html =~ "make_fixture"
    end

    test "the export downloads JSON through the builder mount", %{conn: conn} do
      {trace, _} = captured_interaction()

      conn = get(conn, "/atelier/agents/traces/#{trace.id}/export.json")

      assert conn.status == 200
      assert %{"trace" => %{"id" => id}, "events" => [_]} = Jason.decode!(conn.resp_body)
      assert id == trace.id
    end
  end

  describe "a file a tool wrote" do
    # The infra-build generator writes Terraform into a run's working
    # directory; the person checking the build wants to read main.tf, not the
    # JSON-escaped string inside the call's arguments.
    setup do
      dir = Path.join(Files.root(), "trace-files-#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})
      path = Path.join(dir, "main.tf")

      insert_event(trace.id, 2, "tool_call", %{
        "call_id" => "w1",
        "name" => "write_terraform_file",
        "arguments" => %{
          "file_path" => "./infra/main.tf",
          "terraform_code" => "resource \"a\" \"b\" {}"
        }
      })

      insert_event(trace.id, 3, "tool_result", %{
        "call_id" => "w1",
        "name" => "write_terraform_file",
        "result" => Jason.encode!(%{"success" => true, "path" => path, "bytes_written" => 19})
      })

      %{trace: trace, path: path}
    end

    test "opens in a modal, read from disk", %{conn: conn, trace: trace, path: path} do
      File.write!(path, "resource \"a\" \"b\" {}")

      {:ok, live, html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
      assert html =~ "View main.tf"

      html = live |> element("button", "View main.tf") |> render_click()

      assert html =~ "ab-modal"
      assert html =~ path
      assert html =~ "on disk"
      assert html =~ ~s|resource &quot;a&quot; &quot;b&quot; {}|
      refute html =~ "differs from what this call wrote"

      refute render_click(live, "close_file") =~ "ab-modal"
    end

    test "shows the disk and what the call wrote when they differ", %{
      conn: conn,
      trace: trace,
      path: path
    } do
      File.write!(path, "resource \"a\" \"b\" { changed = true }")

      {:ok, live, _html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
      html = live |> element("button", "View main.tf") |> render_click()

      assert html =~ "differs from what this call wrote"
      assert html =~ "changed = true"
      assert html =~ "What this call wrote"
    end

    test "falls back to what the call wrote once the run's directory is gone", %{
      conn: conn,
      trace: trace
    } do
      {:ok, live, _html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
      html = live |> element("button", "View main.tf") |> render_click()

      assert html =~ "not on disk"
      assert html =~ "what the tool was asked to write"
      assert html =~ ~s|resource &quot;a&quot; &quot;b&quot; {}|
    end

    test "refuses a path outside where tools write", %{conn: conn, trace: trace} do
      {:ok, live, _html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")

      html =
        render_click(live, "view_file", %{"path" => "/etc/passwd", "call_id" => "nope"})

      assert html =~ "not readable from here"
      refute html =~ "root:"
    end

    test "other tools offer no file", %{conn: conn} do
      {trace, _} = captured_interaction(%{trace: %{agent_key: "conversation"}})

      insert_event(trace.id, 2, "tool_call", %{
        "call_id" => "s1",
        "name" => "code_scan",
        "arguments" => %{"path" => "/Users/me/app"}
      })

      {:ok, _live, html} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
      refute html =~ "View "
      refute html =~ "phx-click=\"view_file\""
    end
  end
end

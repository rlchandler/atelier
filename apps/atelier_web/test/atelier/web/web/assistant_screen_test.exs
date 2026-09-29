defmodule Atelier.AssistantScreenTest do
  @moduledoc """
  The Ask panel on the builder's screens: it opens, a scripted turn lands
  its edit in the form the person is looking at, and the page shows it.
  """

  use Atelier.ConnCase, async: false
  use Atelier.Test.ObservabilityCase

  import Phoenix.LiveViewTest

  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  defp script(fun), do: Atelier.Test.install_stub_runtime(content: fun)

  # A turn is a task; the page hears the reply over PubSub. Wait for it.
  defp settle(view) do
    Enum.reduce_while(1..120, nil, fn _, _ ->
      html = render(view)

      if html =~ "Thinking…",
        do:
          (
            Process.sleep(25)
            {:cont, html}
          ),
        else: {:halt, html}
    end)
  end

  defp ask(view, text) do
    view |> element("button[phx-click=ai_open]") |> render_click()
    view |> form("form[phx-submit=ai_send]", %{"text" => text}) |> render_submit()
    settle(view)
  end

  test "every screen with a surface has the Ask button, and the panel opens closed", %{conn: conn} do
    for path <- [
          "/atelier/agents",
          "/atelier/agents/conversation",
          "/atelier/agents/conversation/draft",
          "/atelier/agents/conversation/fixtures",
          "/atelier/agents/conversation/cases",
          "/atelier/agents/conversation/runs",
          "/atelier/agents/new"
        ] do
      {:ok, _view, html} = live(conn, path)
      assert html =~ "✦ Ask", "no Ask button on #{path}"
      refute html =~ ~s|id="ab-assistant"|, "panel open at mount on #{path}"
    end
  end

  test "the panel offers to listen, into the same box the person types in", %{conn: conn} do
    {:ok, view, _} = live(conn, "/atelier/agents/conversation/draft")
    html = view |> element("button[phx-click=ai_open]") |> render_click()

    # The button names the box; the script in the layout fills it and fires
    # the same change event typing does, so what was said is edited or sent
    # like anything else.
    assert html =~ ~s|data-atelier-dictate="ab-assistant-text"|
    assert html =~ ~s|<textarea id="ab-assistant-text" name="text"|
    assert html =~ "Talk"

    html =
      view |> form("form[phx-submit=ai_send]", %{"text" => "make it terser"}) |> render_change()

    assert html =~ "make it terser"
  end

  test "on the draft editor, an edit lands on the working copy unsaved", %{conn: conn} do
    script(fn _definition, _input, opts ->
      Atelier.Test.call_tool(opts, "put_prompt", %{"prompt" => "Be terse. Never guess."})
      "I put a terser prompt on the draft."
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/draft")
    html = ask(view, "make this terser and add a line about never guessing")

    assert html =~ "I put a terser prompt on the draft."
    assert html =~ "⚙ put_prompt"
    assert html =~ "Be terse. Never guess."
    # Unsaved: the draft on record is still the live prompt.
    {:ok, saved} = "conversation" |> Atelier.agent() |> Atelier.draft_definition()
    refute saved.system_prompt == "Be terse. Never guess."
  end

  test "on the fixture form, a described conversation fills the rows", %{conn: conn} do
    script(fn _definition, _input, opts ->
      Atelier.Test.call_tool(opts, "set_messages", %{
        "messages" => [
          %{"role" => "user", "content" => "the deploy failed"},
          %{"role" => "assistant", "content" => "Which version?"},
          %{"role" => "user", "content" => "I don't know, just fix it"}
        ]
      })

      Atelier.Test.call_tool(opts, "set_name", %{
        "name" => "an angry failed deploy",
        "description" => "from the assistant"
      })

      "Three turns are on the form."
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/fixtures/new")
    html = ask(view, "write a fixture where a user reports a failed deploy and gets angry")

    assert html =~ "Three turns are on the form."
    assert html =~ ~s|name="messages[2][content]"|
    assert html =~ "just fix it"
    assert html =~ "an angry failed deploy"
    assert Atelier.fixtures(Atelier.agent("conversation").id) == []
  end

  test "on the case form, assertions are validated before they land", %{conn: conn} do
    agent = Atelier.agent("conversation")

    {:ok, _fixture} =
      Atelier.create_fixture(%{
        agent_id: agent.id,
        name: "deploys",
        input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
      })

    script(fn _definition, _input, opts ->
      bad =
        Atelier.Test.call_tool(opts, "set_assertions", %{
          "assertions" => [%{"tier" => "vibes", "kind" => "good", "config" => %{}}]
        })

      Atelier.Test.call_tool(opts, "set_assertions", %{
        "assertions" => [
          %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "rollback"}},
          %{"tier" => "textual", "kind" => "not_contains", "config" => %{"text" => "deployed"}}
        ]
      })

      Atelier.Test.call_tool(opts, "pick_fixture", %{"name" => "deploys"})
      "#{bad} — then two assertions."
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/cases/new")
    html = ask(view, "it must mention rolling back and never claim it deployed")

    assert html =~ "error:"
    assert html =~ "unknown_tier"
    assert html =~ ~s|value="rollback"|
    assert html =~ ~s|value="deployed"|
    assert html =~ ~s|value="not_contains" selected|
  end

  test "on the runs screen, a proposed fix opens the editor with the prompt on the draft", %{
    conn: conn
  } do
    script(fn _definition, _input, opts ->
      Atelier.Test.call_tool(opts, "propose_prompt_fix", %{"prompt" => "Always name the version."})

      "The fix is on the draft."
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/runs")
    view |> element("button[phx-click=ai_open]") |> render_click()
    view |> form("form[phx-submit=ai_send]", %{"text" => "fix it"}) |> render_submit()

    assert_redirect(view, "/atelier/agents/conversation/draft", 2_000)
    {:ok, definition} = "conversation" |> Atelier.agent() |> Atelier.draft_definition()
    assert definition.system_prompt == "Always name the version."
  end

  test "on a trace, keeping a turn makes the fixture and opens the editor on it", %{conn: conn} do
    {trace, event} = captured_interaction(%{trace: %{kind: "chat", agent_key: "conversation"}})

    script(fn _definition, _input, opts ->
      Atelier.Test.call_tool(opts, "make_fixture", %{"seq" => to_string(event.seq)})
      "Kept it."
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/traces/#{trace.id}")
    view |> element("button[phx-click=ai_open]") |> render_click()
    view |> form("form[phx-submit=ai_send]", %{"text" => "keep that turn"}) |> render_submit()

    # The turn is a task; the navigation is the sign it finished.
    {path, _flash} = assert_redirect(view, 2_000)
    assert path =~ "/atelier/agents/conversation/draft?fixture="
    assert [fixture] = Atelier.fixtures(Atelier.agent("conversation").id)
    assert path == "/atelier/agents/conversation/draft?fixture=#{fixture.id}"
  end

  test "a change request can be commented on, and nothing else", %{conn: conn} do
    ryan = Atelier.actor("ryan", permissions: [:view, :draft])
    agent = Atelier.agent("conversation")
    {:ok, draft} = Atelier.open_draft(agent, ryan)

    {:ok, _} =
      Atelier.save_draft(
        draft,
        Atelier.put_prompt(Atelier.published_definition(agent.key), "Be terse."),
        ryan
      )

    {:ok, cr} = Atelier.propose(Atelier.agent(agent.key), ryan, %{title: "Terser"})

    script(fn _definition, _input, opts ->
      names = Enum.map_join(Keyword.get(opts, :tools, []), ",", & &1.name)
      Atelier.Test.call_tool(opts, "comment", %{"body" => "Looks fine to me."})
      "tools: #{names}"
    end)

    {:ok, view, _} = live(conn, "/atelier/agents/conversation/changes/#{cr.id}")
    html = ask(view, "say it looks fine")

    assert html =~ "tools: comment"
    assert html =~ "Looks fine to me."
  end
end

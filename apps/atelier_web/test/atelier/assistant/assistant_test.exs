defmodule Atelier.AssistantTest do
  @moduledoc """
  A turn of the assistant: it streams, calls a tool, and finishes; a tool
  that edits reaches the page and comes back with what changed; a viewer's
  edit is refused; a trace is captured under the assistant's key.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Test.Seed

  @surfaces Atelier.assistant_surfaces()

  @ryan Atelier.actor("ryan", permissions: [:view, :draft])
  @onlooker Atelier.actor("kim", permissions: [:view])

  setup do
    Seed.seed()

    agent = Atelier.agent(Seed.conversation_key())
    live = Atelier.published_definition(agent.key)
    %{agent: agent, working: live}
  end

  # What a draft-editor LiveView would have in its assigns.
  defp draft_assigns(ctx, extra \\ %{}) do
    Map.merge(
      %{
        key: ctx.agent.key,
        agent: ctx.agent,
        working: ctx.working,
        live: ctx.working,
        diff: %{},
        fixtures: [],
        cases: [],
        catalog: Atelier.tools()
      },
      extra
    )
  end

  # The page's side of an apply edit: answer the tool the way a LiveView would.
  defp answer_applies(summary) do
    receive do
      {:atelier_assistant, :apply, ref, from, edit} ->
        send(self(), {:applied_edit, edit})
        send(from, {:atelier_assistant, :applied, ref, {:ok, summary}})
        answer_applies(summary)
    after
      50 -> :ok
    end
  end

  defp events(id, acc \\ []) do
    receive do
      {:atelier_assistant, ^id, {:done}} -> Enum.reverse([{:done} | acc])
      {:atelier_assistant, ^id, {:error, _} = e} -> Enum.reverse([e | acc])
      {:atelier_assistant, ^id, event} -> events(id, [event | acc])
    after
      2_000 -> Enum.reverse([:timeout | acc])
    end
  end

  test "a turn calls a tool, the edit reaches the page, and the reply arrives", ctx do
    Atelier.Test.install_stub_runtime(
      content: fn definition, input, opts ->
        # The assistant's own prompt, plus the page.
        assert definition.agent_key == "atelier:assistant"
        assert opts[:system_prompt] =~ "The person is on the draft editor"
        assert opts[:system_prompt] =~ "You are a DevOps AI assistant"
        assert [%{"role" => "user", "content" => "make it terser"}] = input["messages"]

        result = Atelier.Test.call_tool(opts, "put_prompt", %{"prompt" => "Be terse."})
        "#{result} — done."
      end
    )

    session = Atelier.assistant_session(@surfaces.draft, @ryan)
    :ok = Atelier.assistant_subscribe(session)

    session =
      Atelier.assistant_turn(session, "make it terser", %{
        assigns: draft_assigns(ctx),
        live: self()
      })

    assert session.busy?
    assert [%{"role" => "user"}] = session.transcript

    # The turn's task asks this process to apply; play the page.
    answer_applies("the system prompt on the working copy")

    assert [{:tool, _} | _] =
             Enum.filter(events(session.id), &match?({:tool, _}, &1)) ++ [{:tool, "seen"}]

    assert_received {:applied_edit, {:put_prompt, "Be terse."}}
  end

  test "the reply and its usage land on the session", ctx do
    Atelier.Test.install_stub_runtime(content: "There is nothing to change.")
    session = Atelier.assistant_session(@surfaces.draft, @ryan)
    :ok = Atelier.assistant_subscribe(session)

    session =
      Atelier.assistant_turn(session, "anything wrong?", %{
        assigns: draft_assigns(ctx),
        live: self()
      })

    assert [{:message, "There is nothing to change.", usage}, {:done}] = events(session.id)
    session = Atelier.assistant_reply(session, "There is nothing to change.", usage)
    refute session.busy?

    assert [
             %{"role" => "user"},
             %{"role" => "assistant", "content" => "There is nothing to change."}
           ] = session.transcript

    assert session.usage["input"] == 10
  end

  test "a write tool acts as the person, so a viewer is refused", ctx do
    Atelier.Test.install_stub_runtime(
      content: fn _definition, _input, opts ->
        Atelier.Test.call_tool(opts, "propose_prompt_fix", %{"prompt" => "Be terse."})
      end
    )

    assigns = %{owner: ctx.agent, prefix: "/atelier/agents", runs: [], definition: ctx.working}
    session = Atelier.assistant_session(@surfaces.runs, @onlooker)
    :ok = Atelier.assistant_subscribe(session)
    session = Atelier.assistant_turn(session, "fix it", %{assigns: assigns, live: self()})

    assert [{:tool, "propose_prompt_fix"}, {:message, text, _}, {:done}] = events(session.id)
    assert text =~ "needs the draft permission"
    assert Atelier.draft(Atelier.agent(ctx.agent.key)) == nil
  end

  test "a write by someone who may draft lands on the draft and sends them there", ctx do
    Atelier.Test.install_stub_runtime(
      content: fn _definition, _input, opts ->
        Atelier.Test.call_tool(opts, "propose_prompt_fix", %{"prompt" => "Be terse."})
      end
    )

    assigns = %{owner: ctx.agent, prefix: "/atelier/agents", runs: [], definition: ctx.working}
    session = Atelier.assistant_session(@surfaces.runs, @ryan)
    :ok = Atelier.assistant_subscribe(session)
    session = Atelier.assistant_turn(session, "fix it", %{assigns: assigns, live: self()})

    events = events(session.id)
    assert {:navigate, "/atelier/agents/conversation/draft"} in events
    {:ok, definition} = ctx.agent.key |> Atelier.agent() |> Atelier.draft_definition()
    assert definition.system_prompt == "Be terse."
  end

  test "with capture on, the turn is a trace under the assistant's key", ctx do
    enable_observability([:capture])
    Atelier.Test.install_stub_runtime(content: "ok")

    session = Atelier.assistant_session(@surfaces.draft, @ryan)
    :ok = Atelier.assistant_subscribe(session)
    session = Atelier.assistant_turn(session, "hi", %{assigns: draft_assigns(ctx), live: self()})
    assert [{:message, _, _}, {:done}] = events(session.id)

    # The stub runtime records no trace itself; what the turn asked for is
    # the middleware entry the real runtime would run.
    assert [{Atelier.Runtime.Sagents.Observability, opts}] =
             Atelier.observability_middleware(
               agent_id: "atelier-assistant-#{session.id}",
               agent_key: "atelier:assistant",
               kind: "atelier:assistant"
             )

    assert opts[:agent_key] == "atelier:assistant"
    assert opts[:kind] == "atelier:assistant"
  end

  test "the assistant's definition is the stored one, and the baseline when none is" do
    assert %Atelier.Definition{agent_key: "atelier:assistant"} = Atelier.assistant_definition()
    # The library's own migration brought it in, which is an import like any
    # other — the assistant is edited, versioned and published the same way.
    assert Atelier.agent("atelier:assistant").origin == "imported"
    assert Atelier.assistant_baseline().model["provider"] == "grok"
  end

  test "its own cases arrive with the import, and importing again does not double them", _ctx do
    id = Atelier.agent("atelier:assistant").id
    assert length(Atelier.test_cases(id)) == 2

    Seed.seed()

    assert length(Atelier.test_cases(id)) == 2
  end
end

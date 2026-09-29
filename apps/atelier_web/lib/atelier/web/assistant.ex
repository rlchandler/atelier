defmodule Atelier.Web.Assistant do
  @moduledoc """
  The chat panel, for any screen with a surface.

  State lives under `socket.assigns.ai`: nil for a screen with no surface,
  else a map with the session and the panel's own bits. A LiveView with a
  surface calls `attach/3` at mount, routes every `"ai_*"` event and the
  `{:atelier_assistant, ...}` messages here, and implements
  `assistant_apply/2` for the edits its surface's apply tools make.

      def mount(...), do: {:ok, socket |> ... |> Assistant.attach(Surfaces.Draft, actor)}
      def handle_event("ai_" <> _ = e, p, s), do: Assistant.handle_event(e, p, s)
      def handle_info({:atelier_assistant, _, _} = m, s), do: Assistant.handle_info(m, s)
      def handle_info({:atelier_assistant, :apply, _, _, _} = m, s), do: Assistant.handle_info(m, s)

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Assistant

  @doc """
  The surfaces this package ships, by the screen they are for.

  The inventory lives here rather than in the facade because a surface is what
  the assistant can see and do on one *screen*, and the screens are this
  package. `Atelier.assistant_surfaces/0` asks this, and answers `%{}` when the
  builder is not installed.
  """
  @spec surfaces() :: %{atom() => module()}
  def surfaces do
    %{
      draft: Atelier.Assistant.Surfaces.Draft,
      fixture: Atelier.Assistant.Surfaces.Fixture,
      case: Atelier.Assistant.Surfaces.Case,
      runs: Atelier.Assistant.Surfaces.Runs,
      trace: Atelier.Assistant.Surfaces.Trace,
      agent: Atelier.Assistant.Surfaces.Agent,
      index: Atelier.Assistant.Surfaces.Index,
      contract: Atelier.Assistant.Surfaces.Contract,
      composition: Atelier.Assistant.Surfaces.Composition,
      change_request: Atelier.Assistant.Surfaces.ChangeRequest,
      new_agent: Atelier.Assistant.Surfaces.NewAgent
    }
  end

  @doc "Give a screen a surface. The panel starts closed; a screen already on this surface keeps its session."
  def attach(%{assigns: %{ai: %{surface: surface}}} = socket, surface, _actor), do: socket

  def attach(socket, surface, actor) do
    Phoenix.Component.assign(socket,
      ai: %{
        surface: surface,
        actor: actor,
        session: nil,
        open?: false,
        input: "",
        streaming: "",
        lines: [],
        error: nil
      }
    )
  end

  @doc "Whether the screen has a surface at all."
  def attached?(%{assigns: %{ai: %{surface: surface}}}) when is_atom(surface), do: true
  def attached?(_socket), do: false

  ## Events -------------------------------------------------------------------

  def handle_event("ai_open", _params, socket) do
    ai = socket.assigns.ai

    session =
      case ai.session do
        nil ->
          session = Assistant.new(ai.surface, ai.actor)
          if Phoenix.LiveView.connected?(socket), do: Assistant.subscribe(session)
          session

        session ->
          session
      end

    {:noreply, put(socket, %{open?: true, session: session, error: nil})}
  end

  def handle_event("ai_close", _params, socket), do: {:noreply, put(socket, %{open?: false})}

  def handle_event("ai_clear", _params, socket) do
    ai = socket.assigns.ai
    if ai.session, do: Assistant.unsubscribe(ai.session)
    session = Assistant.new(ai.surface, ai.actor)
    if Phoenix.LiveView.connected?(socket), do: Assistant.subscribe(session)
    {:noreply, put(socket, %{session: session, lines: [], streaming: "", error: nil, input: ""})}
  end

  def handle_event("ai_change", %{"text" => text}, socket),
    do: {:noreply, put(socket, %{input: text})}

  def handle_event("ai_send", params, socket) do
    ai = socket.assigns.ai
    text = String.trim(params["text"] || ai.input || "")

    cond do
      text == "" ->
        {:noreply, socket}

      ai.session == nil or ai.session.busy? ->
        {:noreply, socket}

      true ->
        env = %{assigns: socket.assigns, live: self()}
        session = Assistant.turn(ai.session, text, env)

        {:noreply,
         put(socket, %{
           session: session,
           input: "",
           streaming: "",
           error: nil,
           lines: ai.lines ++ [{:user, text}]
         })}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  ## Messages -----------------------------------------------------------------

  # An apply edit from a tool, running in the turn's task: the LiveView
  # changes its own form and answers with what changed.
  def handle_info({:atelier_assistant, :apply, ref, from, edit}, socket) do
    view = socket.view

    {socket, answer} =
      if Atelier.Config.exports?(view, :assistant_apply, 2) do
        case view.assistant_apply(socket, edit) do
          {:ok, socket, summary} -> {socket, {:ok, summary}}
          {:error, why} -> {socket, {:error, why}}
          other -> {socket, {:error, "unexpected apply result: #{inspect(other)}"}}
        end
      else
        {socket, {:error, "this screen does not take edits"}}
      end

    send(from, {:atelier_assistant, :applied, ref, answer})
    {:noreply, socket}
  end

  def handle_info(
        {:atelier_assistant, id, event},
        %{assigns: %{ai: %{session: %{id: id}}}} = socket
      ) do
    ai = socket.assigns.ai

    case event do
      {:delta, text} ->
        {:noreply, put(socket, %{streaming: ai.streaming <> text})}

      {:tool, name} ->
        {:noreply, put(socket, %{lines: ai.lines ++ [{:tool, name}]})}

      {:navigate, path} ->
        {:noreply, Phoenix.LiveView.push_navigate(socket, to: path)}

      # A write changed what the page lists; the page reloads it.
      {:reload} ->
        view = socket.view

        if Atelier.Config.exports?(view, :assistant_reload, 1),
          do: {:noreply, view.assistant_reload(socket)},
          else: {:noreply, socket}

      {:message, text, usage} ->
        session = Assistant.reply(ai.session, text, usage)

        {:noreply,
         put(socket, %{session: session, streaming: "", lines: ai.lines ++ [{:assistant, text}]})}

      {:done} ->
        {:noreply, put(socket, %{session: Assistant.settle(ai.session), streaming: ""})}

      {:error, text} ->
        {:noreply,
         put(socket, %{session: Assistant.settle(ai.session), streaming: "", error: text})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info({:atelier_assistant, _id, _event}, socket), do: {:noreply, socket}

  defp put(socket, changes),
    do: Phoenix.Component.assign(socket, ai: Map.merge(socket.assigns.ai, changes))

  ## Rendering ----------------------------------------------------------------

  attr(:ai, :map, required: true)

  @doc "The panel: the transcript so far, what is streaming, and the box to type in."
  def panel(assigns) do
    ~H"""
    <aside class="ab-assistant" id="ab-assistant">
      <div class="ab-assistant-head">
        <strong>Ask</strong>
        <span class="ab-desc">{@ai.surface.name()}</span>
        <span class="ab-row" style="margin-left:auto">
          <button type="button" phx-click="ai_clear" title="Start over">Clear</button>
          <button type="button" phx-click="ai_close" aria-label="Close">×</button>
        </span>
      </div>

      <div class="ab-assistant-body" id="ab-assistant-lines" phx-hook={nil}>
        <p :if={@ai.lines == [] and @ai.streaming == ""} class="ab-empty">
          Ask about what is on this page, or ask for a change — it lands on the page unsaved, for you to keep or not.
        </p>
        <div :for={line <- @ai.lines} class={"ab-assistant-line is-#{elem(line, 0)}"}>
          <%= case line do %>
            <% {:user, text} -> %>
              <div class="ab-assistant-bubble">{text}</div>
            <% {:assistant, text} -> %>
              <div class="ab-assistant-answer">{text}</div>
            <% {:tool, name} -> %>
              <div class="ab-desc ab-mono">⚙ {name}</div>
          <% end %>
        </div>
        <div :if={@ai.streaming != ""} class="ab-assistant-line is-assistant">
          <div class="ab-assistant-answer">{@ai.streaming}<span class="ab-assistant-cursor">▍</span></div>
        </div>
        <p :if={@ai.session && @ai.session.busy? && @ai.streaming == ""} class="ab-desc">Thinking…</p>
        <p :if={@ai.error} class="ab-pill err">{@ai.error}</p>
      </div>

      <form phx-submit="ai_send" phx-change="ai_change" class="ab-assistant-form">
        <textarea id="ab-assistant-text" name="text" rows="3" placeholder="What would you like changed, or explained? Or press Talk and say it." phx-debounce="200" disabled={@ai.session && @ai.session.busy?}>{@ai.input}</textarea>
        <div class="ab-row">
          <button type="submit" class="ab-primary" disabled={@ai.session && @ai.session.busy?}>Send</button>
          <%!-- Speech goes into the box above, to edit or send as it is; the
                script in the root layout does the listening. --%>
          <button type="button" class="ab-dictate" data-atelier-dictate="ab-assistant-text" aria-pressed="false" title="Say it instead of typing; what you say lands in the box to edit or send" disabled={@ai.session && @ai.session.busy?}>
            🎤 Talk
          </button>
          <span :if={@ai.session && @ai.session.usage != %{}} class="ab-desc ab-mono">
            {@ai.session.usage["input"] || 0}→{@ai.session.usage["output"] || 0} tokens
          </span>
        </div>
      </form>
    </aside>
    """
  end
end

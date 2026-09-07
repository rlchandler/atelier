defmodule Atelier.Web.TraceShowLive do
  @moduledoc """
  One trace's timeline, live-tailing while the agent is still running.

  Events are grouped into **turns** by `Atelier.Traces.Timeline` rather than
  rendered in `seq` order — `seq` is emission order, which puts tool calls
  before the interaction that requested them.

  Reached under the trace's agent (`/:agent_key/traces/:id`) or from the
  cross-agent index; a trace opened under the wrong agent is sent to its own.
  From here a captured turn becomes a fixture on the trace's agent, with what
  production answered as a baseline run, and the draft editor opens on it —
  the shortest path there is from "this went wrong in production" to "here is
  an input that reproduces it, now change the prompt".

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Correlation
  alias Atelier.Definitions
  alias Atelier.Files
  alias Atelier.Schema.Trace
  alias Atelier.Tools
  alias Atelier.Traces
  alias Atelier.Traces.Timeline
  alias Atelier.Web.Paths
  alias Atelier.Web.Tools.Show, as: ToolView
  alias Atelier.Web.Traces.Show

  @impl true
  def mount(%{"id" => id} = params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    agent_key = params["agent_key"]
    # Recompute the prefix from the live URL on every navigation; the session's
    # path goes stale under `push_navigate` and would duplicate the agent key.
    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    case Traces.get(id) do
      nil ->
        {:ok,
         assign(socket, prefix: prefix, agent_key: agent_key, trace: nil, page_title: "Trace")}

      %Trace{agent_key: key} = trace
      when is_binary(agent_key) and is_binary(key) and key != agent_key ->
        # The trace belongs to another agent; that agent's screen is the one.
        {:ok, push_navigate(socket, to: Paths.agent_trace(prefix, key, trace.id))}

      trace ->
        if connected?(socket), do: Traces.subscribe(trace.id)

        {:ok,
         socket
         |> assign(
           prefix: prefix,
           agent_key: agent_key,
           agent: trace.agent_key && Definitions.get_agent_by_key(trace.agent_key),
           actor: Atelier.Web.Router.actor_from_session(session),
           trace: trace,
           flash_note: nil,
           file: nil,
           tool: nil,
           tool_name: nil,
           page_title: "Trace · #{trace.kind}"
         )
         |> load()
         |> Atelier.Web.Assistant.attach(
           Atelier.Assistant.Surfaces.Trace,
           Atelier.Web.Router.actor_from_session(session)
         )}
    end
  end

  defp depth(:agent), do: 3
  defp depth(_), do: 2

  defp put_prefix(_params, uri, socket) do
    {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, depth(socket.assigns.live_action)))}
  end

  defp load(socket) do
    trace = socket.assigns.trace
    entries = trace.id |> Traces.events() |> Timeline.build() |> number_turns()

    assign(socket,
      entries: entries,
      tool_total: Timeline.tool_count(entries),
      children: Traces.child_traces(trace.id),
      parent: trace.parent_trace_id && Traces.get(trace.parent_trace_id),
      usage: Traces.usage_with_delegates(trace)
    )
  end

  # Turns are numbered 1, 2, 3 for display; `seq` is emission order across
  # every event and lands turns on non-consecutive values.
  defp number_turns(entries) do
    {numbered, _} =
      Enum.map_reduce(entries, 0, fn
        {:turn, turn}, n -> {{:turn, Map.put(turn, :number, n + 1)}, n + 1}
        entry, n -> {entry, n}
      end)

    numbered
  end

  @impl true
  def handle_info({:atelier_trace, {:event, _event}}, socket) do
    # Rebuild rather than append: a newly arrived interaction can claim tool
    # calls already on screen, so the grouping is not incremental.
    case Traces.get(socket.assigns.trace.id) do
      nil -> {:noreply, socket}
      trace -> {:noreply, socket |> assign(trace: trace) |> load()}
    end
  end

  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info(_message, socket), do: {:noreply, socket}

  # A captured turn opens the new-fixture form pre-filled with the turn's input,
  # on the trace's agent, so it can be reviewed and edited before it is saved —
  # rather than saved silently.
  @impl true
  def handle_event("make_fixture", %{"event_id" => event_id}, socket) do
    case socket.assigns.agent do
      %{} = agent ->
        case Traces.get_event(event_id) do
          %{type: "llm_interaction"} ->
            {:noreply,
             push_navigate(socket,
               to:
                 Paths.new_fixture(socket.assigns.prefix, agent.key) <>
                   "?from_event=" <> event_id
             )}

          _ ->
            {:noreply, assign(socket, flash_note: "That turn can't be captured as a fixture.")}
        end

      _ ->
        {:noreply,
         assign(socket,
           flash_note:
             "This trace is not from an agent the builder has adopted, so there is nowhere to put a fixture."
         )}
    end
  end

  # A file a tool wrote, read from disk now, with what the call asked for as
  # the comparison — or as the fallback when the directory is already gone.
  def handle_event("view_file", %{"path" => path} = params, socket) do
    captured =
      case Traces.get_event(params["call_id"] || "") do
        %{type: "tool_call", payload: %{"name" => tool} = payload} when is_binary(tool) ->
          result =
            case params["result_id"] && Traces.get_event(params["result_id"]) do
              %{payload: %{"result" => result}} -> result
              _ -> nil
            end

          tool |> Files.written(payload["arguments"], result) |> Files.captured(path)

        _ ->
          nil
      end

    {:noreply, assign(socket, file: Files.open(path, captured))}
  end

  def handle_event("close_file", _params, socket), do: {:noreply, assign(socket, file: nil)}

  def handle_event("show_tool", %{"name" => name}, socket),
    do: {:noreply, assign(socket, tool_name: name, tool: Tools.get(name))}

  def handle_event("close_tool", _params, socket),
    do: {:noreply, assign(socket, tool: nil, tool_name: nil)}

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  @impl true
  def render(%{trace: nil} = assigns) do
    ~H"""
    <.shell ai={assigns[:ai]} title="Trace" prefix={@prefix} active={:traces}>
      <div class="ab-card"><p class="ab-empty">No such trace. It may have been pruned.</p></div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell ai={assigns[:ai]}
      title={@trace.kind}
      prefix={@prefix}
      agent_key={@agent && @agent.key}
      active={if @agent, do: :agent_traces, else: :traces}
    >
      <:breadcrumb>
        <a :if={@agent} href={Paths.index(@prefix)}>Agents</a>
        <span :if={@agent}>/ <a href={Paths.agent(@prefix, @agent.key)}>{agent_display_name(@agent.key)}</a> /
          <a href={Paths.agent_traces(@prefix, @agent.key)}>Traces</a> /</span>
        <a :if={is_nil(@agent)} href={Paths.traces(@prefix)}>Traces</a>
        <span :if={is_nil(@agent)}>/</span>
        <span class="ab-mono">{Show.short(@trace.id)}</span>
      </:breadcrumb>

      <:actions>
        <a href={Paths.trace_export(@prefix, @trace.id)} class="ab-button">Export JSON</a>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div class="ab-card">
        <dl class="ab-kv">
          <dt>Status</dt>
          <dd>
            <Show.status status={@trace.status} />
            <span class="ab-mono">{@trace.provider}/{@trace.model}</span>
            <span class="ab-mono">{Show.format_duration(Trace.duration_ms(@trace))}</span>
          </dd>
          <dt>Agent</dt>
          <dd>
            <a :if={@agent} href={Paths.agent(@prefix, @agent.key)} class="ab-mono">{@agent.key}</a>
            <span :if={is_nil(@agent)} class="ab-mono">{@trace.agent_key || @trace.agent_id}</span>
            <span :if={@trace.agent_version_id} class="ab-pill mute">version {Show.short(@trace.agent_version_id)}</span>
          </dd>
          <dt>Counts</dt>
          <dd class="ab-mono">{@trace.event_count} events · {@trace.interaction_count} turns · {@tool_total} tool calls</dd>
          <%!-- Label and value together, so a one-column layout keeps each
                pair adjacent rather than listing all labels then all values. --%>
          <%= for field <- Correlation.fields(), value = Map.get(@trace, field.name), value do %>
            <dt>{field.label}</dt>
            <dd><Show.correlation field={field.name} value={value} /></dd>
          <% end %>
          <dt :if={@parent}>Delegated to by</dt>
          <dd :if={@parent}><a href={Paths.trace(@prefix, @parent.id)}>{@parent.kind}</a></dd>
          <dt :if={@children != []}>Delegated work</dt>
          <dd :if={@children != []}>
            <ul class="ab-items">
              <li :for={child <- @children}>
                <a href={Paths.trace(@prefix, child.id)}>{child.kind}</a>
                <span class="ab-desc">{child.interaction_count} turns · {child.tool_call_count} tool calls</span>
              </li>
            </ul>
            <span class="ab-desc ab-mono">tokens: {total(@usage.own)} own · {total(@usage.delegated)} delegated</span>
          </dd>
          <dt :if={@trace.error}>Error</dt>
          <dd :if={@trace.error} class="ab-mono">{@trace.error}</dd>
        </dl>

        <p :if={@trace.delegated} class="ab-desc">Delegated work — a sub-agent's turns, which its parent's own transcript does not contain.</p>

        <p :if={@trace.dropped_count > 0} class="ab-pill warn">
          {@trace.dropped_count} events were shed under load, so this trace is incomplete. The gaps are real, not an agent that skipped work.
        </p>
      </div>

      <div id="timeline">
        <Show.entry :for={entry <- @entries} entry={entry} trace={@trace} fixture?={not is_nil(@agent)} />
        <div :if={@entries == []} class="ab-card"><p class="ab-empty">No events captured for this trace.</p></div>
      </div>

      <Atelier.Web.Files.file_modal :if={@file} file={@file} />

      <.modal :if={@tool_name} title="Tool" on_close="close_tool">
        <ToolView.contract :if={@tool} contract={@tool} href={Paths.tool(@prefix, @tool_name)} />
        <p :if={is_nil(@tool)} class="ab-empty">
          <span class="ab-mono">{@tool_name}</span> isn't in the catalog — the trace
          named a tool this workspace hasn't adopted, so there's no contract to show.
        </p>
        <:footer>
          <button type="button" phx-click="close_tool" class="ab-button">Close</button>
        </:footer>
      </.modal>
    </.shell>
    """
  end

  defp total(usage) when is_map(usage),
    do: usage |> Map.values() |> Enum.filter(&is_number/1) |> Enum.sum()

  defp total(_usage), do: 0
end

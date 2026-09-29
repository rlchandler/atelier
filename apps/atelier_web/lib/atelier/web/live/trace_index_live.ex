defmodule Atelier.Web.TraceIndexLive do
  @moduledoc """
  Captured traces, live-updating — an agent's, or every agent's.

  The agent-scoped screen is the canonical one: it sits beside the agent's
  fixtures, cases, and runs, and shows what that agent did in production. The
  cross-agent index is for incidents, which start from a conversation or a
  run rather than from an agent; its correlation filters span every agent and
  each row links to the agent's own screen.

  Filters live in the URL, so a filtered view is shareable and survives a
  reload. Correlation filters come from the host's declaration
  (`Atelier.Correlation`): any field marked `filter: true` is a column with a
  click-to-filter button, and the filters compose.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Correlation
  alias Atelier.Definitions
  alias Atelier.Observability
  alias Atelier.Schema.Trace
  alias Atelier.Traces
  alias Atelier.Web.Paths
  alias Atelier.Web.Traces.Show

  @impl true
  def mount(params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    agent_key = params["agent_key"]

    if connected?(socket), do: Traces.subscribe_index()

    {:ok,
     assign(socket,
       prefix: prefix,
       agent_key: agent_key,
       agent: agent_key && Definitions.get_agent_by_key(agent_key),
       page_title: if(agent_key, do: "Traces · #{agent_key}", else: "Traces"),
       filters: %{},
       filterable: Correlation.filterable(),
       agent_keys: if(agent_key, do: [], else: Traces.agent_keys()),
       switches: Observability.settings(),
       traces: [],
       count: 0
     )}
  end

  defp depth(:agent), do: 2
  defp depth(_), do: 1

  @impl true
  def handle_params(params, _uri, socket) do
    keys = filter_keys(socket.assigns.filterable)

    filters =
      params
      |> Map.take(keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    {:noreply, socket |> assign(filters: filters) |> load()}
  end

  # `kind` is not offered: in practice every kind maps to one agent, so the
  # agent is the filter. A URL that still carries one is honoured.
  defp filter_keys(filterable),
    do: ~w(agent_key kind status) ++ Enum.map(filterable, &to_string(&1.name))

  @impl true
  def handle_event("filter", params, socket) do
    keys = filter_keys(socket.assigns.filterable)
    {:noreply, patch_with(socket, Map.take(params, keys))}
  end

  def handle_event("add_filter", %{"key" => key, "val" => value}, socket) do
    if key in filter_keys(socket.assigns.filterable),
      do: {:noreply, patch_with(socket, Map.put(socket.assigns.filters, key, value))},
      else: {:noreply, socket}
  end

  def handle_event("remove_filter", %{"key" => key}, socket) do
    {:noreply, patch_with(socket, Map.delete(socket.assigns.filters, key))}
  end

  def handle_event("clear_filters", _params, socket), do: {:noreply, patch_with(socket, %{})}

  @impl true
  def handle_info({:atelier_trace, {:trace, trace}}, socket) do
    if matches?(trace, socket.assigns), do: {:noreply, load(socket)}, else: {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp patch_with(socket, filters) do
    query =
      filters
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Enum.sort()
      |> URI.encode_query()

    {:noreply, socket} = {:noreply, socket}

    push_patch(socket,
      to: base_path(socket.assigns) <> if(query == "", do: "", else: "?" <> query)
    )
  end

  defp base_path(%{agent_key: nil, prefix: prefix}), do: Paths.traces(prefix)
  defp base_path(%{agent_key: key, prefix: prefix}), do: Paths.agent_traces(prefix, key)

  defp load(socket) do
    filters = socket.assigns.filters

    correlation =
      Enum.flat_map(socket.assigns.filterable, fn field ->
        case Map.get(filters, to_string(field.name)) do
          nil -> []
          value -> [{field.name, value}]
        end
      end)

    # Under an agent the agent is the page; across agents it is a filter.
    traces =
      Traces.list(
        agent_key: socket.assigns.agent_key || filters["agent_key"],
        kind: filters["kind"],
        status: filters["status"],
        filter: correlation
      )

    assign(socket, traces: traces, count: length(traces))
  end

  # A live update only matters when the new trace would be on this screen.
  defp matches?(%Trace{} = trace, assigns) do
    (is_nil(assigns.agent_key) or trace.agent_key == assigns.agent_key) and
      Enum.all?(assigns.filters, fn {key, value} ->
        trace |> Map.get(String.to_existing_atom(key)) |> to_string() == to_string(value)
      end)
  end

  defp trace_agent_label(%Trace{agent_key: nil} = trace), do: trace.kind
  defp trace_agent_label(%Trace{agent_key: key}), do: agent_display_name(key) || key

  # Every kind maps to one agent here, so the name is the kind. It is shown
  # only when the host's label for the run says something more.
  defp kind_differs?(%Trace{agent_key: nil}), do: false

  defp kind_differs?(%Trace{agent_key: key, kind: kind}),
    do: normalize(kind) not in [normalize(key), normalize(agent_display_name(key))]

  # Compare on letters and digits alone. A kind of "infra_build:Ensure Data
  # Safety" is the same identity as the key "infra_build:ensure-data-safety" and
  # the name "Ensure Data Safety" — just punctuated and cased differently — so it
  # says nothing the row does not already show and is not worth a second line.
  defp normalize(nil), do: ""
  defp normalize(string), do: String.replace(String.downcase(string), ~r/[^a-z0-9]/, "")

  defp trace_path(%{agent_key: nil, prefix: prefix}, trace), do: Paths.trace(prefix, trace.id)

  defp trace_path(%{agent_key: key, prefix: prefix}, trace),
    do: Paths.agent_trace(prefix, key, trace.id)

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      title="Traces"
      prefix={@prefix}
      agent_key={@agent && @agent_key}
      active={if @agent_key, do: :agent_traces, else: :traces}
      subtitle={if @agent_key, do: "What this agent did, turn by turn.", else: "Every captured agent turn, across agents — where an incident starts."}
    >
      <:breadcrumb>
        <a :if={@agent_key} href={Paths.index(@prefix)}>Agents</a>
        <span :if={@agent_key}>/ <a href={Paths.agent(@prefix, @agent_key)}>{agent_display_name(@agent_key)}</a> /</span>
        Traces
      </:breadcrumb>

      <div class="ab-card ab-wide">
        <div class="ab-row ab-desc">
          <span :for={key <- [:capture, :redact]}>
            <span class={"ab-pill #{if @switches[key].value, do: "ok", else: "mute"}"}>{key}</span>
          </span>
          <span class="ab-mono">sample {@switches.sample_rate.value} · retention {@switches.retention_days.value}d</span>
        </div>

        <form phx-change="filter" class="ab-row" style="margin-top:.6rem">
          <input type="hidden" name="kind" value={@filters["kind"]} />
          <select :if={is_nil(@agent_key)} name="agent_key">
            <option value="">all agents</option>
            <option :for={key <- @agent_keys} value={key} selected={@filters["agent_key"] == key}>
              {agent_display_name(key) || key}
            </option>
          </select>
          <select name="status">
            <option value="">any status</option>
            <option :for={status <- Trace.statuses()} value={status} selected={@filters["status"] == status}>{status}</option>
          </select>
          <input :for={field <- @filterable} type="hidden" name={field.name} value={@filters[to_string(field.name)]} />
          <span class="ab-desc">{@count} traces</span>
        </form>

        <div :if={@filters != %{}} class="ab-row" style="margin-top:.4rem">
          <span :for={{key, value} <- Enum.sort(@filters)} class="ab-pill mute">
            {key} <span class="ab-mono">{Show.short(value)}</span>
            <button type="button" phx-click="remove_filter" phx-value-key={key} class="ab-star" aria-label="Remove filter">×</button>
          </span>
          <button type="button" phx-click="clear_filters">clear all</button>
        </div>
      </div>

      <div class="ab-card ab-scroll ab-wide">
        <p :if={@count == 0} class="ab-empty">
          No traces match.
          <span :if={not @switches.capture.value}>Capture is currently <strong>off</strong> — nothing is being recorded.</span>
        </p>

        <table :if={@count > 0} class="ab-traces">
          <thead>
            <tr>
              <th class="ab-col-name">{if @agent_key, do: "Trace", else: "Agent"}</th>
              <th :for={field <- @filterable}>{field.label}</th>
              <th>Status</th>
              <th class="ab-col-num">Turns</th>
              <th class="ab-col-num">Tools</th>
              <th>Duration</th>
              <th>Started</th>
            </tr>
          </thead>
          <tbody id="traces">
            <tr :for={trace <- @traces} id={"trace-#{trace.id}"}>
              <%!-- One column for what ran. Under an agent that is already
                    known, so the row is the trace itself; across agents it is
                    the agent, with the host's own name for the job beneath
                    only when it says something the agent's name does not. --%>
              <td class="ab-col-name">
                <a href={trace_path(assigns, trace)} class="ab-truncate">
                  <strong>{if @agent_key, do: Show.short(trace.id), else: trace_agent_label(trace)}</strong>
                </a>
                <div :if={is_nil(@agent_key) && kind_differs?(trace)} class="ab-mono ab-desc ab-truncate" title={trace.kind}>
                  {trace.kind}
                </div>
                <div :if={is_nil(@agent_key) && trace.agent_key} class="ab-mono ab-desc ab-truncate">
                  <a href={Paths.agent_traces(@prefix, trace.agent_key)} title={"All of this agent's traces: " <> trace.agent_key}>{trace.agent_key}</a>
                </div>
                <div class="ab-mono ab-desc ab-truncate">{trace.provider}/{trace.model}</div>
              </td>
              <td :for={field <- @filterable}>
                <Show.correlation field={field.name} value={Map.get(trace, field.name)} filter />
              </td>
              <td>
                <Show.status status={trace.status} />
                <span :if={trace.dropped_count > 0} class="ab-pill warn" title="Events were shed under load — this trace is incomplete">
                  {trace.dropped_count} dropped
                </span>
              </td>
              <td class="ab-mono ab-col-num">{trace.interaction_count}</td>
              <td class="ab-mono ab-col-num">{trace.tool_call_count}</td>
              <td class="ab-mono">{Show.format_duration(Trace.duration_ms(trace))}</td>
              <td class="ab-mono">{Show.format_time(trace.started_at)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end
end

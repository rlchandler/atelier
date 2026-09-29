defmodule Atelier.Web.CompositionTracesLive do
  @moduledoc """
  A composition run, followed node by node.

  Three screens in one module: every composition's runs, one composition's
  runs, and one run. The run screen is the one that answers the question a
  composition raises and a single trace cannot — what each node was handed,
  what it answered, and where that went next — with each node's traces one
  click away.

  A node's runs and traces are found by the node id they recorded, not by a
  position: a node that was moved, relabelled, or run twice is still the same
  node, and that is exactly the case a position gets wrong.

  The lists filter and sort from the URL, so a view of "every infra-build run
  that failed, slowest first" is a link somebody can send.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Runs
  alias Atelier.Schema.Run
  alias Atelier.Schema.Trace
  alias Atelier.Traces
  alias Atelier.Web.Paths
  alias Atelier.Web.Traces.Show

  @impl true
  def mount(params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    key = params["composition_key"]
    composition = key && Compositions.get(key)

    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    socket =
      assign(socket,
        prefix: prefix,
        key: key,
        composition: composition,
        compositions_by_id: Map.new(Compositions.list(), &{&1.id, &1}),
        filters: %{},
        order: {:started, :desc},
        # Which nodes have their per-attempt breakdown open, by node id.
        expanded: MapSet.new(),
        page_title: title(action, composition, key)
      )

    {:ok,
     case action do
       :run -> load_run(socket, params["run_id"])
       _ -> socket
     end}
  end

  defp put_prefix(_params, uri, socket) do
    {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, depth(socket.assigns.live_action)))}
  end

  defp depth(:index), do: 2
  defp depth(:composition), do: 3
  defp depth(:run), do: 4

  defp title(:run, _composition, key), do: "Composition run · #{key}"
  defp title(_action, nil, _key), do: "Composition traces"
  defp title(_action, composition, _key), do: "Traces · #{composition.name || composition.key}"

  defp load_runs(socket) do
    filters = socket.assigns.filters

    opts = [
      composition_id: socket.assigns.composition && socket.assigns.composition.id,
      status: filters["status"],
      mode: filters["mode"],
      order: socket.assigns.order
    ]

    # The composition filter is on the cross-composition list only; under one
    # composition, the composition is the page.
    opts =
      case {socket.assigns.composition, filters["composition"]} do
        {nil, key} when key not in [nil, ""] ->
          Keyword.put(opts, :composition_id, id_for(socket.assigns.compositions_by_id, key))

        _ ->
          opts
      end

    assign(socket, runs: Runs.composition_runs(opts))
  end

  defp id_for(by_id, key) do
    Enum.find_value(by_id, fn {id, composition} -> composition.key == key && id end)
  end

  defp load_run(socket, run_id) do
    composition = socket.assigns.composition

    run =
      case composition && Ecto.UUID.cast(run_id) do
        {:ok, _} -> Runs.get(run_id)
        _ -> nil
      end

    case run do
      %Run{subject: "composition", composition_id: id} = run when id == composition.id ->
        version = Compositions.version(run.execution["composition_version_id"])
        node_runs = Enum.group_by(Atelier.node_runs(run), & &1.node_id)
        traces = Traces.for_composition_run(run.id)

        assign(socket,
          run: run,
          version: version,
          nodes: nodes(run, version, node_runs, traces)
        )

      _ ->
        assign(socket, run: nil, version: nil, nodes: [])
    end
  end

  # One entry per node of the version the run was started from, in topology
  # order — including the ones that have not run yet, so a gated or failed run
  # shows where it stopped and what was still to come.
  defp nodes(run, version, node_runs, traces) do
    completed = run.execution["completed"] || %{}
    approved = run.execution["approved"] || []
    traces_by_node = Enum.group_by(traces, & &1.node_id)
    topology = (version && version.topology) || %{}

    topology
    |> Topology.nodes()
    |> Enum.with_index(1)
    |> Enum.map(fn {node, position} ->
      id = node["id"]
      runs_here = id |> then(&Map.get(node_runs, &1, [])) |> Enum.sort_by(& &1.iteration)
      latest = List.last(runs_here)
      node_traces = Map.get(traces_by_node, id, [])

      %{
        position: position,
        id: id,
        label: node["label"] || id,
        agent_key: node["agent_key"],
        pinned: node["agent_version"],
        reads: node["reads"],
        gate: node["gate"],
        approved?: id in approved,
        verify: node["verify"],
        status: status(node, run, topology, completed, runs_here, approved),
        received: latest && received_text(latest),
        answered: answered_text(node, run, latest),
        error: latest && latest.error,
        traces: with_attempt_labels(node_traces, runs_here),
        attempts: attempts(runs_here, node_traces),
        runs: runs_here
      }
    end)
  end

  defp status(node, run, topology, completed, runs_here, approved) do
    id = node["id"]

    predecessors_done? =
      Enum.all?(Topology.predecessors(topology, id), &Map.has_key?(completed, &1))

    cond do
      Map.has_key?(completed, id) -> :completed
      Enum.any?(runs_here, &(&1.status == "error")) and run.status == "error" -> :failed
      node["gate"] == "approval" and id not in approved and predecessors_done? -> :gated
      runs_here != [] -> :repairing
      predecessors_done? and run.status == "running" -> :pending
      true -> :not_reached
    end
  end

  # What the node was handed: the user message the engine built for it. The
  # whole thing, since the hand-off is the point of this screen.
  defp received_text(%Run{request: request}) do
    request
    |> Map.get("messages", [])
    |> Enum.find(&(&1["role"] == "user"))
    |> case do
      %{"content" => content} when is_binary(content) -> content
      _ -> nil
    end
  end

  # What it wrote, read back out of the run's shared state, because that is the
  # value the next node actually sees — not the last attempt's raw answer.
  defp answered_text(node, run, latest) do
    state = run.execution["state"] || %{}

    case Enum.map(List.wrap(node["writes"]), &Map.get(state, &1)) do
      [] -> latest && Run.response_text(latest)
      values -> values |> Enum.reject(&is_nil/1) |> written(latest)
    end
  end

  defp written([], latest), do: latest && Run.response_text(latest)
  defp written(values, _latest), do: Enum.map_join(values, "\n\n", &to_text/1)

  defp to_text(value) when is_binary(value), do: value
  defp to_text(value), do: inspect(value)

  # Each trace beside the attempt that produced it, so a repaired node reads
  # "attempt 2 of 3" rather than as three unlabelled traces.
  defp with_attempt_labels(traces, runs) do
    Enum.map(traces, fn trace ->
      index = Enum.find_index(runs, &(&1.id == trace.node_run_id))
      Map.put(trace, :attempt, index && index + 1)
    end)
  end

  # Every attempt at a node, in order, each with how it ended and its trace —
  # so a node that repaired can be opened to see why the earlier tries did not
  # stick, not only the one that finally did.
  defp attempts(runs, traces) do
    runs
    |> Enum.with_index(1)
    |> Enum.map(fn {run, number} ->
      %{
        number: number,
        status: run.status,
        error: run.error,
        answer: Run.response_text(run),
        latency_ms: run.latency_ms,
        trace: Enum.find(traces, &(&1.node_run_id == run.id))
      }
    end)
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{live_action: :run}} = socket),
    do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    filters =
      params
      |> Map.take(~w(status mode composition))
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    {:noreply,
     socket
     |> assign(filters: filters, order: order_from(params))
     |> load_runs()}
  end

  # Only what the query can order by, so a hand-edited URL cannot ask for a
  # column that does not exist.
  defp order_from(params) do
    field = Enum.find(Runs.composition_run_orders(), :started, &(to_string(&1) == params["by"]))

    {field, if(params["dir"] == "asc", do: :asc, else: :desc)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     patch_with(socket, Map.take(params, ~w(status mode composition)), socket.assigns.order)}
  end

  def handle_event("sort", %{"by" => by}, socket) do
    {current, direction} = socket.assigns.order
    field = Enum.find(Runs.composition_run_orders(), :started, &(to_string(&1) == by))

    # Clicking the column already sorted turns it around; a new column starts
    # at the end people mean first — newest, slowest, and errors before the
    # runs that worked.
    flipped = if field == current, do: flip(direction), else: :desc

    {:noreply, patch_with(socket, socket.assigns.filters, {field, flipped})}
  end

  def handle_event("clear_filters", _params, socket),
    do: {:noreply, patch_with(socket, %{}, socket.assigns.order)}

  def handle_event("toggle_attempts", %{"id" => id}, socket) do
    expanded =
      if MapSet.member?(socket.assigns.expanded, id),
        do: MapSet.delete(socket.assigns.expanded, id),
        else: MapSet.put(socket.assigns.expanded, id)

    {:noreply, assign(socket, expanded: expanded)}
  end

  defp flip(:desc), do: :asc
  defp flip(:asc), do: :desc

  defp patch_with(socket, filters, {field, direction}) do
    query =
      filters
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Enum.concat(by: to_string(field), dir: to_string(direction))
      |> Enum.sort()
      |> URI.encode_query()

    push_patch(socket, to: base_path(socket.assigns) <> "?" <> query)
  end

  defp base_path(%{composition: nil, prefix: prefix}), do: Paths.composition_traces(prefix)
  defp base_path(%{key: key, prefix: prefix}), do: Paths.composition_traces(prefix, key)

  @impl true
  def render(%{live_action: :run} = assigns) do
    ~H"""
    <.shell
      title={"Run " <> Show.short((@run && @run.id) || "")}
      prefix={@prefix}
      active={:composition_traces}
      subject={@composition && {:composition, @key}}
    >
      <:breadcrumb>
        <a href={Paths.compositions(@prefix)}>Compositions</a>
        / <a :if={@composition} href={Paths.composition(@prefix, @key)}>
          {@composition.name || @composition.key}
        </a>
        <span :if={is_nil(@composition)}>{@key}</span>
        / <a href={Paths.composition_traces(@prefix, @key)}>Traces</a>
        / <span class="ab-mono">{Show.short((@run && @run.id) || "")}</span>
      </:breadcrumb>

      <:title_meta :if={@run}>
        <Show.status status={@run.status} />
        <span class="ab-pill mute">{@run.mode}</span>
        <span :if={@version} class="ab-pill mute">v{@version.version}</span>
      </:title_meta>

      <div :if={is_nil(@run)} class="ab-card">
        <p class="ab-empty">No such run of this composition.</p>
      </div>

      <div :if={@run} class="ab-card">
        <dl class="ab-kv">
          <dt>Run</dt>
          <dd class="ab-mono">{@run.id}</dd>
          <dt>Label</dt>
          <dd>{@run.label}</dd>
          <dt>Started</dt>
          <dd class="ab-mono">{Show.format_time(@run.inserted_at)}</dd>
          <dt>Duration</dt>
          <dd class="ab-mono">{Show.format_duration(@run.latency_ms)}</dd>
          <dt :if={@run.error}>Error</dt>
          <dd :if={@run.error} class="ab-mono">{@run.error}</dd>
        </dl>
      </div>

      <div :for={node <- @nodes} class="ab-card" id={"node-#{node.id}"}>
        <div class="ab-item-head">
          <span class="ab-facet-label">{node.position}</span>
          <strong>{node.label}</strong>
          <a
            :if={node.agent_key && node.traces != []}
            href={trace_path(@prefix, List.first(node.traces))}
            target="_blank"
            rel="noopener"
            class="ab-mono"
            title="Open this agent's trace for this run in a new tab"
          >
            {node.agent_key}
          </a>
          <%!-- No trace for this node: plain text, not a link, so a linked
                agent key always means "a trace is one click away". --%>
          <span
            :if={node.agent_key && node.traces == []}
            class="ab-mono ab-desc"
            title="No trace was captured for this node"
          >
            {node.agent_key}
          </span>
          <span :if={node.pinned} class="ab-pill mute">v{node.pinned}</span>
          <.node_status status={node.status} />
          <span
            :if={length(node.runs) > 1}
            phx-click="toggle_attempts"
            phx-value-id={node.id}
            class="ab-pill warn ab-clickable"
            role="button"
            tabindex="0"
            title="Show every attempt at this node and how each one ended"
          >
            {length(node.runs)} attempts {if node.id in @expanded, do: "▾", else: "▸"}
          </span>
          <span :if={node.gate} class="ab-pill warn">gate: {node.gate}</span>
          <span :if={node.gate && node.approved?} class="ab-pill ok">approved</span>
          <span :if={node.verify} class="ab-pill mute">verify: {node.verify}</span>
        </div>

        <p :if={node.status == :gated} class="ab-empty">
          Waiting for a person to approve before this node runs.
        </p>
        <p :if={node.status == :not_reached} class="ab-empty">The run did not reach this node.</p>
        <p :if={node.status == :pending} class="ab-empty">Not run yet.</p>

        <details :if={node.received} class="ab-var">
          <summary>Received — what the engine handed this node</summary>
          <pre class="ab-prompt">{node.received}</pre>
        </details>

        <div :if={node.answered} class="ab-var">
          <span class="ab-facet-label">Wrote</span>
          <pre class="ab-prompt">{node.answered}</pre>
        </div>
        <p :if={node.error} class="ab-mono" style="white-space:pre-wrap;color:var(--ab-err)">
          {node.error}
        </p>

        <%!-- Opened from the "N attempts" pill: each try in order, so a node
              that only stuck on a retry shows what the earlier ones did. --%>
        <div :if={node.id in @expanded and length(node.runs) > 1} class="ab-var">
          <div :for={attempt <- node.attempts} class="ab-attempt">
            <div class="ab-item-head">
              <span class="ab-facet-label">Attempt {attempt.number}</span>
              <Show.status status={attempt.status} />
              <span :if={attempt.latency_ms} class="ab-mono ab-desc">
                {Show.format_duration(attempt.latency_ms)}
              </span>
              <a
                :if={attempt.trace}
                href={trace_path(@prefix, attempt.trace)}
                target="_blank"
                rel="noopener"
                class="ab-mono"
                title="Open this attempt's trace in a new tab"
              >
                Open trace
              </a>
            </div>
            <p :if={attempt.error} class="ab-mono" style="white-space:pre-wrap;color:var(--ab-err)">
              {attempt.error}
            </p>
            <details :if={attempt.answer not in [nil, ""]} class="ab-var">
              <summary class="ab-desc">Answer</summary>
              <pre class="ab-prompt">{attempt.answer}</pre>
            </details>
          </div>
        </div>

        <div :if={node.traces != []} class="ab-var">
          <span class="ab-facet-label">Traces</span>
          <ul class="ab-items">
            <li :for={trace <- node.traces}>
              <span class="ab-row">
                <a href={trace_path(@prefix, trace)}>
                  <strong>Open trace</strong> <span class="ab-mono">{Show.short(trace.id)}</span>
                </a>
                <span :if={trace.attempt} class="ab-pill mute">attempt {trace.attempt}</span>
                <Show.status status={trace.status} />
                <span class="ab-mono ab-desc">
                  {trace.interaction_count} turns · {trace.tool_call_count} tool calls · {Show.format_duration(
                    Trace.duration_ms(trace)
                  )}
                </span>
              </span>
            </li>
          </ul>
        </div>
        <p :if={node.traces == [] and node.runs != []} class="ab-desc" style="padding-left:0">
          No trace was captured for this node — capture may have been off, or it never reached the model.
        </p>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      title={if @composition, do: "Traces", else: "Composition traces"}
      subtitle={
        if @composition,
          do: "Every run of this composition, node by node.",
          else: "Every composition run, newest first. Open one to follow it node by node."
      }
      prefix={@prefix}
      active={if @composition, do: :composition_traces, else: :compositions}
      subject={@composition && {:composition, @key}}
    >
      <:breadcrumb>
        <a href={Paths.compositions(@prefix)}>Compositions</a>
        / <a :if={@composition} href={Paths.composition(@prefix, @key)}>
          {@composition.name || @composition.key}
        </a>
        <span :if={@composition}>/</span>
        Traces
      </:breadcrumb>

      <div class="ab-card ab-wide">
        <form phx-change="filter" class="ab-row">
          <select :if={is_nil(@composition)} name="composition">
            <option value="">all compositions</option>
            <option
              :for={composition <- sorted(@compositions_by_id)}
              value={composition.key}
              selected={@filters["composition"] == composition.key}
            >
              {composition.name || composition.key}
            </option>
          </select>
          <select name="status">
            <option value="">any status</option>
            <option
              :for={status <- Run.statuses()}
              value={status}
              selected={@filters["status"] == status}
            >
              {status}
            </option>
          </select>
          <select name="mode">
            <option value="">any mode</option>
            <option
              :for={mode <- ~w(replay stubbed integration)}
              value={mode}
              selected={@filters["mode"] == mode}
            >
              {mode}
            </option>
          </select>
          <span class="ab-desc">{length(@runs)} runs</span>
          <button :if={@filters != %{}} type="button" phx-click="clear_filters">clear all</button>
        </form>
      </div>

      <div :if={@runs == []} class="ab-card">
        <p :if={@filters == %{}} class="ab-empty">No composition runs yet.</p>
        <p :if={@filters != %{}} class="ab-empty">No composition run matches.</p>
      </div>

      <div :if={@runs != []} class="ab-card ab-scroll ab-wide">
        <table>
          <thead>
            <tr>
              <th :if={is_nil(@composition)}>Composition</th>
              <th>Run</th>
              <th><.sort by="status" label="Status" order={@order} /></th>
              <th>Nodes</th>
              <th><.sort by="started" label="Started" order={@order} /></th>
              <th><.sort by="duration" label="Duration" order={@order} /></th>
            </tr>
          </thead>
          <tbody id="composition-runs">
            <tr :for={run <- @runs} id={"composition-run-#{run.id}"}>
              <td :if={is_nil(@composition)}>
                <a
                  :if={@compositions_by_id[run.composition_id]}
                  href={Paths.composition(@prefix, @compositions_by_id[run.composition_id].key)}
                >
                  {@compositions_by_id[run.composition_id].name ||
                    @compositions_by_id[run.composition_id].key}
                </a>
                <span :if={is_nil(@compositions_by_id[run.composition_id])} class="ab-empty">—</span>
              </td>
              <td>
                <a
                  :if={composition_key(@compositions_by_id, run, @key)}
                  href={
                    Paths.composition_trace(
                      @prefix,
                      composition_key(@compositions_by_id, run, @key),
                      run.id
                    )
                  }
                  class="ab-mono"
                >
                  <strong>{Show.short(run.id)}</strong>
                </a>
                <div class="ab-desc" style="padding-left:0">{run.label}</div>
              </td>
              <td>
                <Show.status status={run.status} />
                <span class="ab-pill mute">{run.mode}</span>
              </td>
              <td class="ab-mono">{map_size(run.execution["completed"] || %{})}</td>
              <td class="ab-mono">{Show.format_time(run.inserted_at)}</td>
              <td class="ab-mono">{Show.format_duration(run.latency_ms)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end

  # A column that sorts: the header itself, with an arrow on the one in force.
  attr(:by, :string, required: true)
  attr(:label, :string, required: true)
  attr(:order, :any, required: true)

  defp sort(assigns) do
    {field, direction} = assigns.order
    assigns = assign(assigns, active?: to_string(field) == assigns.by, direction: direction)

    ~H"""
    <button type="button" phx-click="sort" phx-value-by={@by} class="ab-sort">
      {@label}{arrow(@active?, @direction)}
    </button>
    """
  end

  defp arrow(false, _direction), do: ""
  defp arrow(true, :asc), do: " ↑"
  defp arrow(true, :desc), do: " ↓"

  defp sorted(by_id), do: by_id |> Map.values() |> Enum.sort_by(&(&1.name || &1.key))

  attr(:status, :atom, required: true)

  defp node_status(assigns) do
    ~H"""
    <span :if={@status == :completed} class="ab-pill ok">completed</span>
    <span :if={@status == :gated} class="ab-pill warn">awaiting approval</span>
    <span :if={@status == :repairing} class="ab-pill warn">repairing</span>
    <span :if={@status == :failed} class="ab-pill err">failed</span>
    <span :if={@status == :pending} class="ab-pill mute">pending</span>
    <span :if={@status == :not_reached} class="ab-pill mute">not reached</span>
    """
  end

  defp composition_key(_by_id, _run, key) when is_binary(key), do: key

  defp composition_key(by_id, run, nil) do
    case by_id[run.composition_id] do
      nil -> nil
      composition -> composition.key
    end
  end

  defp trace_path(prefix, %Trace{agent_key: key, id: id}) when is_binary(key),
    do: Paths.agent_trace(prefix, key, id)

  defp trace_path(prefix, %Trace{id: id}), do: Paths.trace(prefix, id)
end

defmodule Atelier.Web.ChainTracesLive do
  @moduledoc """
  A chain run, followed step by step.

  Three screens in one module: every chain's runs, one chain's runs, and one
  run. The run screen is the one that answers the question a chain raises
  and a single trace cannot — what each step was handed, what it answered,
  and where that went next — with each step's traces one click away.

  A step's traces are found by the run and step the trace recorded when it
  was captured; a run older than that recording shows its steps from the
  chain run itself and says the traces are not tied to it.

  The lists filter and sort from the URL, so a view of "every infra-build run
  that failed, slowest first" is a link somebody can send.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Chains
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
    key = params["chain_key"]
    chain = key && Chains.get(key)

    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    socket =
      assign(socket,
        prefix: prefix,
        key: key,
        chain: chain,
        chains_by_id: Map.new(Chains.list(), &{&1.id, &1}),
        filters: %{},
        order: {:started, :desc},
        # Which steps have their per-attempt breakdown open (by position).
        expanded: MapSet.new(),
        page_title: title(action, chain, key)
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
  defp depth(:chain), do: 3
  defp depth(:run), do: 4

  defp title(:run, _chain, key), do: "Chain run · #{key}"
  defp title(_action, nil, _key), do: "Chain traces"
  defp title(_action, chain, _key), do: "Traces · #{chain.name || chain.key}"

  defp load_runs(socket) do
    filters = socket.assigns.filters

    opts = [
      chain_id: socket.assigns.chain && socket.assigns.chain.id,
      status: filters["status"],
      mode: filters["mode"],
      order: socket.assigns.order
    ]

    # The chain filter is on the cross-chain list only; under one chain the
    # chain is the page.
    opts =
      case {socket.assigns.chain, filters["chain"]} do
        {nil, key} when key not in [nil, ""] ->
          Keyword.put(opts, :chain_id, chain_id_for(socket.assigns.chains_by_id, key))

        _ ->
          opts
      end

    assign(socket, runs: Runs.chain_runs(opts))
  end

  defp chain_id_for(chains_by_id, key) do
    Enum.find_value(chains_by_id, fn {id, chain} -> chain.key == key && id end)
  end

  defp load_run(socket, run_id) do
    chain = socket.assigns.chain

    run =
      case chain && Ecto.UUID.cast(run_id) do
        {:ok, _} -> Runs.get(run_id)
        _ -> nil
      end

    case run do
      %Run{subject: "chain", chain_id: chain_id} = run when chain_id == chain.id ->
        version = Chains.version(run.version_id)
        step_runs = Enum.group_by(Atelier.chain_step_runs(run), & &1.step_position)
        traces = Traces.for_chain_run(run.id)

        assign(socket,
          run: run,
          version: version,
          steps: steps(run, version, step_runs, traces),
          untied?: traces == [] and step_runs != %{}
        )

      _ ->
        assign(socket, run: nil, version: nil, steps: [], untied?: false)
    end
  end

  # One entry per step of the version the run pinned, in order — including
  # the ones that have not run yet, so a gated or failed run shows where it
  # stopped and what was still to come.
  defp steps(run, version, step_runs, traces) do
    recorded = Map.new(run.execution["steps"] || [], &{&1["position"], &1})
    attempts = run.execution["attempts"] || %{}
    traces_by_position = Enum.group_by(traces, & &1.step_position)
    gate_at = gated_position(run, version)

    defined =
      case version do
        %{steps: steps} -> Enum.sort_by(steps, & &1["position"])
        nil -> Enum.map(run.request["steps"] || [], &%{"name" => &1})
      end

    defined
    |> Enum.with_index(1)
    |> Enum.map(fn {step, index} ->
      position = step["position"] || index
      entry = recorded[position]
      runs_here = Map.get(step_runs, position, [])
      latest = List.last(runs_here)
      position_traces = Map.get(traces_by_position, position, [])

      %{
        position: position,
        name: step["name"],
        agent_key: step["agent_key"],
        pinned: step["agent_version"],
        handoff: step["handoff"] || "accumulate",
        gate: step["gate"],
        verify: step["verify"],
        status: status(entry, runs_here, run, position, gate_at),
        attempts: length(Map.get(attempts, to_string(position), [])),
        received: latest && received_text(latest),
        answered: (entry && entry["output"]) || (latest && Run.response_text(latest)),
        error: latest && latest.error,
        traces: with_run_labels(position_traces, runs_here),
        attempts_detail: attempts_detail(runs_here, position_traces),
        runs: runs_here
      }
    end)
  end

  defp gated_position(%Run{status: "gated"} = run, %{steps: steps}) do
    done = Enum.map(run.execution["steps"] || [], & &1["position"])

    steps
    |> Enum.sort_by(& &1["position"])
    |> Enum.find(&(&1["position"] not in done))
    |> then(&(&1 && &1["position"]))
  end

  defp gated_position(_run, _version), do: nil

  defp status(%{"status" => "completed"}, _runs, _run, _position, _gate), do: :completed
  defp status(_entry, _runs, _run, position, gate) when position == gate, do: :gated

  defp status(_entry, runs, run, _position, _gate) do
    cond do
      Enum.any?(runs, &(&1.status == "error")) and run.status == "error" -> :failed
      runs != [] -> :repairing
      run.status == "running" -> :pending
      true -> :not_reached
    end
  end

  # What the step was handed: the user message the runner built for it. The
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

  # Each trace beside the attempt that produced it, so a repaired step reads
  # "attempt 2 of 3" rather than as three unlabelled traces.
  defp with_run_labels(traces, runs) do
    Enum.map(traces, fn trace ->
      index = Enum.find_index(runs, &(&1.id == trace.step_run_id))
      Map.put(trace, :attempt, index && index + 1)
    end)
  end

  # Every attempt of a step, in order, each with how it ended and its trace —
  # so a step that repaired can be opened to see why the earlier tries did not
  # stick, not only the one that finally did.
  defp attempts_detail(runs, traces) do
    runs
    |> Enum.with_index(1)
    |> Enum.map(fn {run, number} ->
      %{
        number: number,
        status: run.status,
        error: run.error,
        answer: Run.response_text(run),
        latency_ms: run.latency_ms,
        trace: Enum.find(traces, &(&1.step_run_id == run.id))
      }
    end)
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{live_action: :run}} = socket),
    do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    filters =
      params
      |> Map.take(~w(status mode chain))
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
    field =
      Enum.find(Runs.chain_run_orders(), :started, &(to_string(&1) == params["by"]))

    {field, if(params["dir"] == "asc", do: :asc, else: :desc)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply, patch_with(socket, Map.take(params, ~w(status mode chain)), socket.assigns.order)}
  end

  def handle_event("sort", %{"by" => by}, socket) do
    {current, direction} = socket.assigns.order
    field = Enum.find(Runs.chain_run_orders(), :started, &(to_string(&1) == by))

    # Clicking the column already sorted turns it around; a new column starts
    # at the end people mean first — newest, slowest, and errors before the
    # runs that worked.
    flipped = if field == current, do: flip(direction), else: :desc

    {:noreply, patch_with(socket, socket.assigns.filters, {field, flipped})}
  end

  def handle_event("clear_filters", _params, socket),
    do: {:noreply, patch_with(socket, %{}, socket.assigns.order)}

  def handle_event("toggle_attempts", %{"position" => position}, socket) do
    position = String.to_integer(position)

    expanded =
      if MapSet.member?(socket.assigns.expanded, position),
        do: MapSet.delete(socket.assigns.expanded, position),
        else: MapSet.put(socket.assigns.expanded, position)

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

  defp base_path(%{chain: nil, prefix: prefix}), do: Paths.chain_traces(prefix)
  defp base_path(%{key: key, prefix: prefix}), do: Paths.chain_traces(prefix, key)

  @impl true
  def render(%{live_action: :run} = assigns) do
    ~H"""
    <.shell
      title={"Run " <> Show.short(@run && @run.id || "")}
      prefix={@prefix}
      active={:chain_traces}
      subject={@chain && {:chain, @key}}
    >
      <:breadcrumb>
        <a href={Paths.chains(@prefix)}>Chains</a>
        / <a :if={@chain} href={Paths.chain(@prefix, @key)}>{@chain.name || @chain.key}</a>
        <span :if={is_nil(@chain)}>{@key}</span>
        / <a href={Paths.chain_traces(@prefix, @key)}>Traces</a>
        / <span class="ab-mono">{Show.short((@run && @run.id) || "")}</span>
      </:breadcrumb>

      <:title_meta :if={@run}>
        <Show.status status={@run.status} />
        <span class="ab-pill mute">{@run.mode}</span>
        <span :if={@version} class="ab-pill mute">chain v{@version.version}</span>
      </:title_meta>

      <div :if={is_nil(@run)} class="ab-card">
        <p class="ab-empty">No such run of this chain.</p>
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
        <p :if={@untied?} class="ab-pill warn">
          This run predates trace tagging: its steps are shown from the run itself, and its traces are not tied to it.
        </p>
      </div>

      <div :for={step <- @steps} class="ab-card" id={"step-#{step.position}"}>
        <div class="ab-item-head">
          <span class="ab-facet-label">Step {step.position}</span>
          <strong>{step.name}</strong>
          <a
            :if={step.agent_key && step.traces != []}
            href={trace_path(@prefix, List.first(step.traces))}
            target="_blank"
            rel="noopener"
            class="ab-mono"
            title="Open this agent's trace for this run in a new tab"
          >
            {step.agent_key}
          </a>
          <%!-- No trace for this step (e.g. a run older than trace tagging): plain
                text, not a link, so a linked agent key always means "a trace is
                one click away" and never leads somewhere unexpected. --%>
          <span
            :if={step.agent_key && step.traces == []}
            class="ab-mono ab-desc"
            title="No trace was captured for this step"
          >
            {step.agent_key}
          </span>
          <span :if={step.pinned} class="ab-pill mute">v{step.pinned}</span>
          <.step_status status={step.status} />
          <span
            :if={length(step.runs) > 1}
            phx-click="toggle_attempts"
            phx-value-position={step.position}
            class="ab-pill warn ab-clickable"
            role="button"
            tabindex="0"
            title="Show every attempt of this step and how each one ended"
          >
            {length(step.runs)} attempts {if step.position in @expanded, do: "▾", else: "▸"}
          </span>
          <span :if={step.gate} class="ab-pill warn">gate: {step.gate}</span>
          <span :if={step.verify} class="ab-pill mute">verify: {step.verify}</span>
        </div>

        <p :if={step.status == :gated} class="ab-empty">
          Waiting for a person to approve before this step runs.
        </p>
        <p :if={step.status == :not_reached} class="ab-empty">The run did not reach this step.</p>
        <p :if={step.status == :pending} class="ab-empty">Not run yet.</p>

        <details :if={step.received} class="ab-var">
          <summary>Received — what the runner handed this step</summary>
          <pre class="ab-prompt">{step.received}</pre>
        </details>

        <div :if={step.answered} class="ab-var">
          <span class="ab-facet-label">Answered</span>
          <pre class="ab-prompt">{step.answered}</pre>
        </div>
        <p :if={step.error} class="ab-mono" style="white-space:pre-wrap;color:var(--ab-err)">
          {step.error}
        </p>

        <%!-- Opened from the "N attempts" pill: each try in order, so a step that
              only stuck on a retry shows what the earlier ones did wrong. --%>
        <div :if={step.position in @expanded and length(step.runs) > 1} class="ab-var">
          <div :for={attempt <- step.attempts_detail} class="ab-attempt">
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
            <p
              :if={attempt.error}
              class="ab-mono"
              style="white-space:pre-wrap;color:var(--ab-err)"
            >
              {attempt.error}
            </p>
            <details :if={attempt.answer not in [nil, ""]} class="ab-var">
              <summary class="ab-desc">Answer</summary>
              <pre class="ab-prompt">{attempt.answer}</pre>
            </details>
          </div>
        </div>

        <div :if={step.traces != []} class="ab-var">
          <span class="ab-facet-label">Traces</span>
          <ul class="ab-items">
            <li :for={trace <- step.traces}>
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
        <p
          :if={step.traces == [] and step.runs != [] and not @untied?}
          class="ab-desc"
          style="padding-left:0"
        >
          No trace was captured for this step — capture may have been off, or the step never reached the model.
        </p>

        <%!-- The hand-off: how the next step reads this one. --%>
        <p :if={next_step(@steps, step)} class="ab-desc" style="padding-left:0;margin-top:.6rem">
          ↓ <strong>{next_step(@steps, step).name}</strong>
          reads {if next_step(@steps, step).handoff == "last_message",
            do: "only this step's answer",
            else: "the chain's input and every answer so far, this one included"}
          <span class="ab-pill mute">{next_step(@steps, step).handoff}</span>
        </p>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      title={if @chain, do: "Traces", else: "Chain traces"}
      subtitle={
        if @chain,
          do: "Every run of this chain, step by step.",
          else: "Every chain run, newest first. Open one to follow it step by step."
      }
      prefix={@prefix}
      active={if @chain, do: :chain_traces, else: :chains}
      subject={@chain && {:chain, @key}}
    >
      <:breadcrumb>
        <a href={Paths.chains(@prefix)}>Chains</a>
        / <a :if={@chain} href={Paths.chain(@prefix, @key)}>{@chain.name || @chain.key}</a>
        <span :if={@chain}>/</span>
        Traces
      </:breadcrumb>

      <div class="ab-card ab-wide">
        <form phx-change="filter" class="ab-row">
          <select :if={is_nil(@chain)} name="chain">
            <option value="">all chains</option>
            <option
              :for={chain <- chains(@chains_by_id)}
              value={chain.key}
              selected={@filters["chain"] == chain.key}
            >
              {chain.name || chain.key}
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
        <p :if={@filters == %{}} class="ab-empty">No chain runs yet.</p>
        <p :if={@filters != %{}} class="ab-empty">No chain run matches.</p>
      </div>

      <div :if={@runs != []} class="ab-card ab-scroll ab-wide">
        <table>
          <thead>
            <tr>
              <th :if={is_nil(@chain)}>Chain</th>
              <th>Run</th>
              <th><.sort by="status" label="Status" order={@order} /></th>
              <th>Steps</th>
              <th><.sort by="started" label="Started" order={@order} /></th>
              <th><.sort by="duration" label="Duration" order={@order} /></th>
            </tr>
          </thead>
          <tbody id="chain-runs">
            <tr :for={run <- @runs} id={"chain-run-#{run.id}"}>
              <td :if={is_nil(@chain)}>
                <a
                  :if={@chains_by_id[run.chain_id]}
                  href={Paths.chain(@prefix, @chains_by_id[run.chain_id].key)}
                >
                  {@chains_by_id[run.chain_id].name || @chains_by_id[run.chain_id].key}
                </a>
                <span :if={is_nil(@chains_by_id[run.chain_id])} class="ab-empty">—</span>
              </td>
              <td>
                <a
                  :if={chain_key(@chains_by_id, run, @key)}
                  href={Paths.chain_trace(@prefix, chain_key(@chains_by_id, run, @key), run.id)}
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
              <td class="ab-mono">
                {length(run.execution["steps"] || [])}/{length(run.request["steps"] || [])}
              </td>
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

  defp chains(chains_by_id),
    do: chains_by_id |> Map.values() |> Enum.sort_by(&(&1.name || &1.key))

  attr(:status, :atom, required: true)

  defp step_status(assigns) do
    ~H"""
    <span :if={@status == :completed} class="ab-pill ok">completed</span>
    <span :if={@status == :gated} class="ab-pill warn">awaiting approval</span>
    <span :if={@status == :repairing} class="ab-pill warn">repairing</span>
    <span :if={@status == :failed} class="ab-pill err">failed</span>
    <span :if={@status == :pending} class="ab-pill mute">pending</span>
    <span :if={@status == :not_reached} class="ab-pill mute">not reached</span>
    """
  end

  defp next_step(steps, step), do: Enum.find(steps, &(&1.position == step.position + 1))

  defp chain_key(_chains, _run, key) when is_binary(key), do: key

  defp chain_key(chains, run, nil) do
    case chains[run.chain_id] do
      nil -> nil
      chain -> chain.key
    end
  end

  defp trace_path(prefix, %Trace{agent_key: key, id: id}) when is_binary(key),
    do: Paths.agent_trace(prefix, key, id)

  defp trace_path(prefix, %Trace{id: id}), do: Paths.trace(prefix, id)
end

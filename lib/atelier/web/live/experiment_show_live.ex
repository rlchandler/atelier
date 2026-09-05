defmodule Atelier.Web.ExperimentShowLive do
  @moduledoc """
  One experiment: the runs tried, the request being edited, and what came
  back — three panes, because the loop is "look at what happened, change one
  thing, see whether it is better", and all three have to be visible at once.

  Editing a run **forks** rather than overwriting, so a response always stays
  with the request that produced it. Running an unchanged request appends a
  sample, so the spread is visible instead of one lucky answer. A run that
  looks like the answer goes onto the agent's draft in one step, and from
  there through a change request like any other edit.

  Reached under the experiment's agent (`/:agent_key/experiments/:id`) or
  from the cross-agent index; one opened under the wrong agent is sent to its
  own.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Experiments
  alias Atelier.Runs
  alias Atelier.Runtime
  alias Atelier.Schema.Run
  alias Atelier.Web.Paths
  alias Atelier.Web.Router
  alias Atelier.Web.Testing.Messages
  alias Atelier.Web.Testing.RunsView

  @impl true
  def mount(%{"id" => id} = params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    agent_key = params["agent_key"]

    case Experiments.get(id) do
      nil ->
        {:ok,
         assign(socket,
           prefix: prefix,
           agent_key: agent_key,
           experiment: nil,
           page_title: "Experiment"
         )}

      experiment ->
        agent = Experiments.agent(experiment)

        cond do
          (is_binary(agent_key) and agent) && agent.key != agent_key ->
            {:ok, push_navigate(socket, to: Paths.agent_experiment(prefix, agent.key, id))}

          true ->
            if connected?(socket), do: Experiments.subscribe(id)

            {:ok,
             socket
             |> assign(
               prefix: prefix,
               agent_key: agent_key,
               agent: agent,
               actor: Router.actor_from_session(session),
               experiment: experiment,
               selected_id: experiment.baseline_run_id,
               compare_id: nil,
               flash_note: nil,
               replay?: Runtime.supports?(:replay),
               page_title: "Experiment · #{experiment.title}"
             )
             |> load()
             |> seed_editor()}
        end
    end
  end

  defp depth(:agent), do: 3
  defp depth(_), do: 2

  defp load(socket) do
    experiment = Experiments.get!(socket.assigns.experiment.id)
    runs = Experiments.runs(experiment)

    assign(socket,
      experiment: experiment,
      runs: runs,
      fixture: Experiments.fixture(experiment),
      totals: Experiments.totals(experiment),
      selected: find(runs, socket.assigns.selected_id),
      compare: find(runs, socket.assigns.compare_id)
    )
  end

  defp find(_runs, nil), do: nil
  defp find(runs, id), do: Enum.find(runs, &(&1.id == id))

  # The editor works on strings; the JSON fields are parsed when a run is
  # asked for, so an in-progress edit can be invalid without the form fighting.
  defp seed_editor(socket) do
    request = Experiments.request_of(socket.assigns.experiment, socket.assigns.selected)
    assign(socket, draft: draft_from(request, socket))
  end

  # Messages are the shared conversation rows. Tools are the schemas the
  # model is offered: the captured ones and the agent's from the catalog, each
  # on or off, because a tool's description is prompt surface and taking one
  # away is an experiment worth running.
  defp draft_from(request, socket) do
    params = request["params"] || %{}
    offered = request["tools"] || []

    %{
      "provider" => request["provider"] || "",
      "model" => request["model"] || "",
      "temperature" => to_string(params["temperature"] || ""),
      "system" => request["system"] || "",
      "messages" => Messages.from_input(request["messages"]),
      "tools" => tool_pool(offered, socket.assigns.agent),
      "offered" => Enum.map(offered, & &1["name"]),
      "params" => params
    }
  end

  defp tool_pool(captured, agent) do
    from_catalog =
      case agent && Atelier.Drafts.definition(agent) do
        {:ok, definition} ->
          definition.tools
          |> List.wrap()
          |> Enum.map(&Atelier.Tools.get/1)
          |> Enum.reject(&is_nil/1)
          |> Enum.map(
            &%{
              "name" => &1.name,
              "description" => &1.description || "",
              "parameters_schema" => &1.input_schema
            }
          )

        _ ->
          []
      end

    Enum.uniq_by(captured ++ from_catalog, & &1["name"])
  end

  defp request_from_draft(draft) do
    params =
      (draft["params"] || %{})
      |> Map.drop(["temperature"])
      |> put_temperature(draft["temperature"])

    %{
      "provider" => draft["provider"],
      "model" => draft["model"],
      "params" => params,
      "system" => draft["system"],
      "messages" => Messages.to_input(draft["messages"], editor_tools(draft)),
      "tools" => Enum.filter(draft["tools"], &(&1["name"] in draft["offered"]))
    }
  end

  # The offered tools, in the shape the conversation editor wants for calls.
  defp editor_tools(draft) do
    draft["tools"]
    |> Enum.filter(&(&1["name"] in draft["offered"]))
    |> Enum.map(fn tool ->
      %{
        name: tool["name"],
        description: tool["description"],
        variables: Atelier.Tools.Variable.from_schema(tool["parameters_schema"] || %{})
      }
    end)
  end

  # Checkboxes only post when ticked; the hidden "seen" marker says the
  # form was submitted at all, so an unticked list means none rather than
  # "keep what was there".
  defp put_offered(draft, %{"tools_seen" => _} = params) do
    offered = params["offered"] |> List.wrap() |> Enum.filter(&is_binary/1)
    Map.put(draft, "offered", offered)
  end

  defp put_offered(draft, _params), do: draft

  defp put_temperature(params, value) when value in [nil, ""], do: params

  defp put_temperature(params, value) do
    case Float.parse(to_string(value)) do
      {number, _} -> Map.put(params, "temperature", number)
      :error -> params
    end
  end

  ## Events -------------------------------------------------------------------

  @impl true
  def handle_event("select", %{"id" => id}, socket) do
    {:noreply, socket |> assign(selected_id: id) |> load() |> seed_editor()}
  end

  def handle_event("select_start", _params, socket) do
    {:noreply, socket |> assign(selected_id: nil) |> load() |> seed_editor()}
  end

  def handle_event("compare", %{"compare_id" => id}, socket) do
    {:noreply, socket |> assign(compare_id: blank_to_nil(id)) |> load()}
  end

  def handle_event("edit", params, socket) do
    draft = socket.assigns.draft

    draft =
      draft
      |> Map.merge(Map.take(params, ~w(provider model temperature system)))
      |> Map.put("messages", Messages.from_params(params["messages"], draft["messages"]))
      |> put_offered(params)

    {:noreply, assign(socket, draft: draft)}
  end

  # The conversation editor's own events.
  def handle_event("msg_" <> _ = event, params, socket) do
    draft = socket.assigns.draft
    rows = Messages.update(draft["messages"], event, params, editor_tools(draft))
    {:noreply, assign(socket, draft: Map.put(draft, "messages", rows))}
  end

  def handle_event("run", params, socket) do
    {:noreply, socket} = handle_event("edit", params, socket)
    request = request_from_draft(socket.assigns.draft)

    # Clamped: `samples` arrives from the client, and each run spends money.
    samples = params |> Map.get("samples", "1") |> to_integer() |> min(10) |> max(1)
    parent = socket.assigns.selected

    socket =
      Enum.reduce(1..samples, socket, fn _index, acc ->
        case Experiments.run(acc.assigns.experiment, request,
               parent_run_id: parent && parent.id,
               actor: acc.assigns.actor
             ) do
          {:ok, run} -> assign(acc, selected_id: run.id, flash_note: note_for(run))
          {:error, reason} -> assign(acc, flash_note: "Could not run: #{inspect(reason)}")
        end
      end)

    {:noreply, socket |> load() |> seed_editor()}
  end

  def handle_event("sample", %{"id" => id}, socket) do
    with %Run{} = run <- find(socket.assigns.runs, id),
         {:ok, sample} <-
           Experiments.sample(socket.assigns.experiment, run, actor: socket.assigns.actor) do
      {:noreply,
       socket
       |> assign(selected_id: sample.id, flash_note: note_for(sample))
       |> load()
       |> seed_editor()}
    else
      _ -> {:noreply, assign(socket, flash_note: "Could not sample that run.")}
    end
  end

  def handle_event("rate", %{"run_id" => id, "rating" => rating}, socket),
    do: review(socket, id, %{rating: to_integer(rating)})

  def handle_event("note", %{"run_id" => id, "notes" => notes}, socket),
    do: review(socket, id, %{notes: notes})

  def handle_event("choose", %{"id" => id}, socket) do
    case Experiments.choose(socket.assigns.experiment, id) do
      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not choose: #{inspect(reason)}")}
    end
  end

  def handle_event("close_experiment", _params, socket) do
    {:ok, _} = Experiments.close(socket.assigns.experiment)
    {:noreply, load(socket)}
  end

  def handle_event("reopen_experiment", _params, socket) do
    {:ok, _} = Experiments.update(socket.assigns.experiment, %{status: "open"})
    {:noreply, load(socket)}
  end

  def handle_event("update_title", %{"title" => title}, socket) do
    case Experiments.update(socket.assigns.experiment, %{title: title}) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, _} -> {:noreply, socket}
    end
  end

  def handle_event("update_hypothesis", %{"hypothesis" => hypothesis}, socket) do
    case Experiments.update(socket.assigns.experiment, %{hypothesis: hypothesis}) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, _} -> {:noreply, socket}
    end
  end

  # The chosen answer onto the draft, then to the editor where it becomes a
  # change request like any other edit.
  def handle_event("to_draft", %{"id" => id}, socket) do
    with %Run{} = run <- find(socket.assigns.runs, id),
         {:ok, _draft} <-
           Experiments.to_draft(socket.assigns.experiment, run, socket.assigns.actor) do
      {:noreply,
       push_navigate(socket, to: Paths.draft(socket.assigns.prefix, socket.assigns.agent.key))}
    else
      {:error, {:held_by, who}} ->
        {:noreply,
         assign(socket,
           flash_note: "The draft is held by #{who}; take it over from the draft editor first."
         )}

      {:error, :forbidden} ->
        {:noreply,
         assign(socket, flash_note: "Putting this on the draft needs the draft permission.")}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not update the draft: #{inspect(reason)}")}

      _ ->
        {:noreply, socket}
    end
  end

  defp review(socket, id, attrs) do
    with %Run{} = run <- find(socket.assigns.runs, id),
         {:ok, _} <- Experiments.review_run(socket.assigns.experiment, run, attrs) do
      {:noreply, load(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:atelier_experiment, _event}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp note_for(%Run{status: "completed", seq: seq}), do: "Run #{seq} recorded."

  defp note_for(%Run{status: status, seq: seq, error: error}),
    do: "Run #{seq} #{status}: #{error}"

  defp to_integer(value) when is_integer(value), do: value

  defp to_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, _} -> number
      :error -> 1
    end
  end

  defp to_integer(_), do: 1

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # Against the picked run when one is picked, else against the baseline —
  # "is this better than what we started with" is the common question.
  defp comparison(assigns) do
    base =
      assigns.compare || Enum.find(assigns.runs, &(&1.id == assigns.experiment.baseline_run_id))

    if base && assigns.selected && base.id != assigns.selected.id,
      do: Runs.compare(base, assigns.selected),
      else: nil
  end

  defp label(%Run{label: label, seq: seq}), do: label || "run #{seq}"

  defp index_path(%{agent: nil, prefix: prefix}), do: Paths.experiments(prefix)
  defp index_path(%{agent: agent, prefix: prefix}), do: Paths.agent_experiments(prefix, agent.key)

  ## Render -------------------------------------------------------------------

  @impl true
  def render(%{experiment: nil} = assigns) do
    ~H"""
    <.shell title="Experiment" prefix={@prefix} active={:experiments}>
      <div class="ab-card"><p class="ab-empty">No such experiment.</p></div>
    </.shell>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, comparison: comparison(assigns))

    ~H"""
    <.shell
      title={@experiment.title}
      prefix={@prefix}
      agent_key={@agent && @agent.key}
      active={if @agent, do: :agent_experiments, else: :experiments}
    >
      <:breadcrumb>
        <a :if={@agent} href={Paths.index(@prefix)}>Agents</a>
        <span :if={@agent}>/ <a href={Paths.agent(@prefix, @agent.key)}>{agent_display_name(@agent.key)}</a> /</span>
        <a href={index_path(assigns)}>Experiments</a>
        <span>/</span>
        <span class="ab-mono">{String.slice(@experiment.id, 0, 8)}</span>
      </:breadcrumb>

      <:title_meta>
        <span class={"ab-pill #{status_class(@experiment.status)}"}>{@experiment.status}</span>
        <span class="ab-pill mute">{@experiment.origin}</span>
      </:title_meta>

      <:actions>
        <a href={Paths.experiment_export(@prefix, @experiment.id)} class="ab-button">Export JSON</a>
        <a :if={length(@runs) > 1} href={Paths.experiment_compare(@prefix, @experiment.id)} class="ab-button">Comparison .md</a>
        <button :if={@experiment.status == "open"} phx-click="close_experiment">Close without an answer</button>
        <button :if={@experiment.status != "open"} phx-click="reopen_experiment">Reopen</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div class="ab-card">
        <form phx-change="update_title" phx-submit="update_title">
          <label class="ab-field">
            <span>Title</span>
            <input type="text" name="title" value={@experiment.title} phx-debounce="500" />
          </label>
        </form>
        <form phx-change="update_hypothesis" phx-submit="update_hypothesis">
          <label class="ab-field">
            <span>Hypothesis</span>
            <input type="text" name="hypothesis" value={@experiment.hypothesis} placeholder="What do you expect to change, and why?" phx-debounce="500" />
          </label>
        </form>
        <dl class="ab-kv">
          <dt>Runs</dt>
          <dd class="ab-mono">{@totals.completed} completed of {@totals.runs} · {@totals.input_tokens}→{@totals.output_tokens} tokens</dd>
          <dt :if={@experiment.source["trace_id"]}>Source</dt>
          <dd :if={@experiment.source["trace_id"]}>
            <a href={Paths.trace(@prefix, @experiment.source["trace_id"])} class="ab-mono">trace {String.slice(@experiment.source["trace_id"], 0, 8)}</a>
            <span class="ab-desc">{@experiment.source["kind"]}</span>
          </dd>
          <dt :if={@fixture}>Input</dt>
          <dd :if={@fixture}>
            <a :if={@agent} href={Paths.fixtures(@prefix, @agent.key)}>{@fixture.name}</a>
            <span :if={is_nil(@agent)}>{@fixture.name}</span>
          </dd>
        </dl>
      </div>

      <p :if={not @replay?} class="ab-pill warn">
        This node cannot replay, so nothing here will reach a provider. Export the experiment and iterate where it can.
      </p>

      <div class="ab-experiment">
        <div>
          <.run_tree runs={@runs} experiment={@experiment} selected={@selected} />
        </div>
        <div>
          <.editor draft={@draft} selected={@selected} replay?={@replay?} />
        </div>
        <div>
          <.response selected={@selected} experiment={@experiment} runs={@runs} compare={@compare} comparison={@comparison} agent={@agent} />
        </div>
      </div>
    </.shell>
    """
  end

  attr(:runs, :list, required: true)
  attr(:experiment, :map, required: true)
  attr(:selected, :any, default: nil)

  defp run_tree(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Runs</h2>
      <button phx-click="select_start" class={["ab-run-row", is_nil(@selected) && "is-active"]}>
        <strong>Start from scratch</strong>
        <span class="ab-desc">the experiment's starting prompt</span>
      </button>
      <button
        :for={run <- @runs}
        phx-click="select"
        phx-value-id={run.id}
        id={"run-#{run.id}"}
        class={["ab-run-row", @selected && @selected.id == run.id && "is-active", run.parent_run_id && "is-fork"]}
      >
        <span class="ab-row">
          <strong>{label(run)}</strong>
          <span class={"ab-pill #{if run.status == "completed", do: "ok", else: "err"}"}>{run.status}</span>
          <span :if={@experiment.baseline_run_id == run.id} class="ab-pill mute">baseline</span>
          <span :if={@experiment.chosen_run_id == run.id} class="ab-pill ok">chosen</span>
        </span>
        <span class="ab-desc ab-mono">
          #{run.seq}
          <span :if={run.rating}>{String.duplicate("★", run.rating)}</span>
          <span :if={run.latency_ms}>{run.latency_ms}ms</span>
        </span>
      </button>
      <p :if={@runs == []} class="ab-empty">No runs yet. Edit the request and run it.</p>
    </div>
    """
  end

  attr(:draft, :map, required: true)
  attr(:selected, :any, default: nil)
  attr(:replay?, :boolean, default: true)

  defp editor(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Request</h2>
      <p class="ab-desc">
        {if @selected, do: "Running forks from #{label(@selected)}; it is never modified.", else: "Running records the first run."}
      </p>
      <form phx-change="edit" phx-submit="run" id="experiment-editor">
        <div class="ab-row">
          <label class="ab-field">
            <span>Provider</span>
            <input type="text" name="provider" value={@draft["provider"]} />
          </label>
          <label class="ab-field">
            <span>Model</span>
            <input type="text" name="model" value={@draft["model"]} class="ab-mono" />
          </label>
          <label class="ab-field">
            <span>Temperature</span>
            <input type="text" name="temperature" value={@draft["temperature"]} />
          </label>
        </div>

        <label class="ab-field">
          <span>System prompt</span>
          <textarea name="system" rows="14" class="ab-mono">{@draft["system"]}</textarea>
        </label>

        <details>
          <summary>Messages ({length(@draft["messages"])})</summary>
          <Messages.rows rows={@draft["messages"]} tools={editor_tools(@draft)} />
        </details>

        <details>
          <summary>Tools offered ({length(@draft["offered"])} of {length(@draft["tools"])}) — descriptions are prompt surface</summary>
          <input type="hidden" name="tools_seen" value="1" />
          <p :if={@draft["tools"] == []} class="ab-empty">Nothing was offered, and the agent names no tools.</p>
          <label :for={tool <- @draft["tools"]} class="ab-check" style="display:flex;margin:.3rem 0">
            <input type="checkbox" name="offered[]" value={tool["name"]} checked={tool["name"] in @draft["offered"]} />
            <span>
              <span class="ab-mono">{tool["name"]}</span>
              <span class="ab-desc">{tool["description"]}</span>
            </span>
          </label>
        </details>

        <div class="ab-row" style="margin-top:.6rem">
          <button type="submit" name="samples" value="1" class="ab-primary" disabled={not @replay?}>Run</button>
          <button type="submit" name="samples" value="3" disabled={not @replay?}>Run ×3</button>
          <span class="ab-desc">one model call · nothing executes · costs real tokens</span>
        </div>
      </form>
    </div>
    """
  end

  attr(:selected, :any, default: nil)
  attr(:experiment, :map, required: true)
  attr(:runs, :list, required: true)
  attr(:compare, :any, default: nil)
  attr(:comparison, :any, default: nil)
  attr(:agent, :any, default: nil)

  defp response(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Response</h2>
      <p :if={is_nil(@selected)} class="ab-empty">Pick a run to see what came back.</p>
      <div :if={@selected}>
        <p :if={@selected.status == "error"} class="ab-pill err">{@selected.error}</p>
        <pre class="ab-prompt">{Run.response_text(@selected)}</pre>

        <% calls = RunsView.interactions(@selected) |> List.first() |> Kernel.||(%{}) |> Map.get("tool_calls", []) %>
        <details :if={calls != []}>
          <summary>Tool calls the model wanted (not executed)</summary>
          <pre class="ab-prompt">{Jason.encode!(calls, pretty: true)}</pre>
        </details>

        <div class="ab-row" style="margin-top:.6rem">
          <span class="ab-mono">
            <button :for={n <- 1..5} phx-click="rate" phx-value-run_id={@selected.id} phx-value-rating={n} class="ab-star">
              {if @selected.rating && @selected.rating >= n, do: "★", else: "☆"}
            </button>
          </span>
          <button phx-click="sample" phx-value-id={@selected.id}>Sample again</button>
          <button :if={@experiment.chosen_run_id != @selected.id} phx-click="choose" phx-value-id={@selected.id}>
            Mark as the answer
          </button>
          <button :if={@agent} phx-click="to_draft" phx-value-id={@selected.id} class="ab-primary">
            Put on the draft
          </button>
        </div>
        <p :if={@agent} class="ab-desc">
          Putting a run on the draft replaces the draft's prompt and model with this run's, as sent — any <span class="ab-mono">{"{{variable}}"}</span> the draft used goes back in the editor.
        </p>

        <form phx-change="note" phx-submit="note">
          <input type="hidden" name="run_id" value={@selected.id} />
          <label class="ab-field">
            <span>Notes</span>
            <textarea name="notes" rows="2" placeholder="What is better or worse here?" phx-debounce="500">{@selected.notes}</textarea>
          </label>
        </form>
      </div>
    </div>

    <div :if={@selected} class="ab-card">
      <h2>Compare</h2>
      <form phx-change="compare">
        <select name="compare_id">
          <option value="">against the baseline</option>
          <option :for={run <- @runs} :if={run.id != @selected.id} value={run.id} selected={@compare && @compare.id == run.id}>
            {label(run)}
          </option>
        </select>
      </form>
      <p :if={is_nil(@comparison)} class="ab-empty">Nothing to compare this run with yet.</p>
      <RunsView.comparison :if={@comparison} comparison={@comparison} />
    </div>
    """
  end

  defp status_class("resolved"), do: "ok"
  defp status_class("abandoned"), do: "mute"
  defp status_class(_), do: "warn"
end

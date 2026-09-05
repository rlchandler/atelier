defmodule Atelier.Web.ExperimentIndexLive do
  @moduledoc """
  Experiments — an agent's, or every agent's — and the two ways to start one
  without a captured trace: from a prompt, and from another node's export.

  The agent-scoped screen is the canonical one, beside the agent's fixtures,
  cases, runs, and traces. The cross-agent index answers "what is anyone
  iterating on", and each row links to its agent's screen.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definitions
  alias Atelier.Experiments
  alias Atelier.Web.Paths
  alias Atelier.Web.Router

  @impl true
  def mount(params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))
    agent_key = params["agent_key"]

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       agent_key: agent_key,
       agent: agent_key && Definitions.get_agent_by_key(agent_key),
       actor: Router.actor_from_session(session),
       page_title: if(agent_key, do: "Experiments · #{agent_key}", else: "Experiments"),
       new: nil,
       flash_note: nil
     )
     |> allow_upload(:import, accept: ~w(.json), max_entries: 1, max_file_size: 20_000_000)
     |> load()}
  end

  defp depth(:agent), do: 2
  defp depth(_), do: 1

  defp load(socket) do
    experiments = Experiments.list(agent_key: socket.assigns.agent_key)
    agents = Map.new(Definitions.list_agents(), &{&1.id, &1})

    assign(socket, experiments: experiments, agents: agents, count: length(experiments))
  end

  ## Events -------------------------------------------------------------------

  @impl true
  def handle_event("open_new", _params, socket) do
    {:noreply,
     assign(socket,
       new: %{
         "title" => "",
         "hypothesis" => "",
         "agent_key" => socket.assigns.agent_key || "",
         "new_key" => "",
         "new_name" => "",
         "provider" => "",
         "model" => "",
         "system_prompt" => "",
         "message" => ""
       }
     )}
  end

  def handle_event("close_new", _params, socket), do: {:noreply, assign(socket, new: nil)}

  def handle_event("new_change", params, socket) do
    {:noreply,
     assign(socket,
       new: Map.merge(socket.assigns.new, Map.take(params, Map.keys(socket.assigns.new)))
     )}
  end

  def handle_event("new_submit", params, socket) do
    form =
      Map.merge(socket.assigns.new || %{}, Map.take(params, Map.keys(socket.assigns.new || %{})))

    attrs =
      %{
        "title" => form["title"],
        "hypothesis" => form["hypothesis"],
        "system_prompt" => form["system_prompt"],
        "provider" => blank_to_nil(form["provider"]),
        "model" => blank_to_nil(form["model"]),
        "messages" =>
          case String.trim(form["message"] || "") do
            "" -> []
            text -> [%{"role" => "user", "content" => text}]
          end
      }
      |> put_agent(form)

    case Experiments.create_blank(attrs, socket.assigns.actor) do
      {:ok, experiment} ->
        {:noreply, push_navigate(socket, to: show_path(socket.assigns, experiment))}

      {:error, reason} ->
        {:noreply, assign(socket, new: form, flash_note: describe(reason))}
    end
  end

  def handle_event("validate_import", _params, socket), do: {:noreply, socket}

  def handle_event("import", _params, socket) do
    results =
      consume_uploaded_entries(socket, :import, fn %{path: path}, _entry ->
        {:ok, import_file(path, socket.assigns.actor)}
      end)

    case results do
      [{:ok, experiment}] ->
        {:noreply, push_navigate(socket, to: show_path(socket.assigns, experiment))}

      [{:error, reason}] ->
        {:noreply, assign(socket, flash_note: describe(reason))}

      _ ->
        {:noreply, assign(socket, flash_note: "Choose a file to import.")}
    end
  end

  defp put_agent(attrs, %{"agent_key" => key} = form) do
    case String.trim(key || "") do
      "" -> Map.put(attrs, "new_agent", %{"key" => form["new_key"], "name" => form["new_name"]})
      key -> Map.put(attrs, "agent_key", key)
    end
  end

  # Untrusted input: parse, then let the context validate and sanitise.
  defp import_file(path, actor) do
    with {:ok, contents} <- File.read(path),
         {:ok, payload} <- Jason.decode(contents),
         {:ok, experiment} <- Experiments.import(payload, actor) do
      {:ok, experiment}
    else
      {:error, %Jason.DecodeError{}} -> {:error, :invalid_json}
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  end

  defp describe(:invalid_json), do: "That file isn't valid JSON."
  defp describe(:invalid_export), do: "That isn't an experiment export."
  defp describe({:unsupported_format, v}), do: "Unsupported export format (#{inspect(v)})."
  defp describe(:no_agent), do: "Pick an agent, or give the new one a key."
  defp describe({:unknown_agent, key}), do: "No agent under #{key}."
  defp describe({:invalid_key, key}), do: "#{inspect(key)} is not a key a host could ask for."
  defp describe({:exists, key}), do: "There is already an agent under #{key}."
  defp describe(:forbidden), do: "Authoring an agent needs the draft permission."
  defp describe(reason), do: "Could not create the experiment: #{inspect(reason)}"

  defp show_path(%{agent_key: nil, prefix: prefix}, experiment),
    do: Paths.experiment(prefix, experiment.id)

  defp show_path(%{agent_key: key, prefix: prefix}, experiment),
    do: Paths.agent_experiment(prefix, key, experiment.id)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)

  ## Render -------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      title="Experiments"
      subtitle={
        if @agent_key,
          do: "What has been tried against this agent's prompt.",
          else: "Change one thing about a captured interaction, run it, and compare. Every iteration is kept."
      }
      prefix={@prefix}
      agent_key={@agent && @agent.key}
      active={if @agent, do: :agent_experiments, else: :experiments}
    >
      <:breadcrumb>
        <a :if={@agent} href={Paths.index(@prefix)}>Agents</a>
        <span :if={@agent}>/ <a href={Paths.agent(@prefix, @agent.key)}>{agent_display_name(@agent.key)}</a> /</span>
        <span>Experiments</span>
      </:breadcrumb>

      <:actions>
        <button phx-click="open_new" class="ab-primary">New experiment</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div class="ab-card">
        <form phx-change="validate_import" phx-submit="import" class="ab-row">
          <span class="ab-facet-label">Import an export</span>
          <.live_file_input upload={@uploads.import} />
          <button type="submit">Import</button>
          <span class="ab-desc">Runs on this node's keys, never on a key in the file.</span>
        </form>
      </div>

      <div class="ab-card">
        <p :if={@count == 0} class="ab-empty">
          No experiments yet. Open a trace and choose <strong>Experiment on this</strong> on any turn, or start one from a prompt.
        </p>
        <div :if={@count > 0} class="ab-scroll">
          <table>
            <thead>
              <tr>
                <th>Title</th>
                <th :if={is_nil(@agent)}>Agent</th>
                <th>Origin</th>
                <th>Status</th>
                <th>Created</th>
              </tr>
            </thead>
            <tbody id="experiments">
              <tr :for={experiment <- @experiments} id={"experiment-#{experiment.id}"}>
                <td><a href={show_path(assigns, experiment)}>{experiment.title}</a></td>
                <td :if={is_nil(@agent)} class="ab-mono">
                  <a :if={@agents[experiment.agent_id]} href={Paths.agent_experiments(@prefix, @agents[experiment.agent_id].key)}>
                    {@agents[experiment.agent_id].key}
                  </a>
                </td>
                <td><span class="ab-pill mute">{experiment.origin}</span></td>
                <td><span class={"ab-pill #{status_class(experiment.status)}"}>{experiment.status}</span></td>
                <td class="ab-mono">{Calendar.strftime(experiment.inserted_at, "%Y-%m-%d %H:%M")}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <.modal :if={@new} title="New experiment" on_close="close_new">
        <form phx-change="new_change" phx-submit="new_submit" id="new-experiment">
          <label class="ab-field">
            <span>Title</span>
            <input type="text" name="title" value={@new["title"]} placeholder="What are you trying to find out?" />
          </label>
          <label class="ab-field">
            <span>Hypothesis</span>
            <input type="text" name="hypothesis" value={@new["hypothesis"]} />
          </label>

          <div class="ab-facet">
            <span class="ab-facet-label">Agent</span>
            <select name="agent_key" disabled={not is_nil(@agent_key)}>
              <option value="">— a new agent —</option>
              <option :for={{_id, agent} <- @agents} value={agent.key} selected={agent.key == @new["agent_key"]}>
                {agent.key}
              </option>
            </select>
          </div>

          <div :if={@new["agent_key"] in [nil, ""]} class="ab-row">
            <label class="ab-field">
              <span>New agent key</span>
              <input type="text" name="new_key" value={@new["new_key"]} placeholder="support:triage" />
            </label>
            <label class="ab-field">
              <span>Name</span>
              <input type="text" name="new_name" value={@new["new_name"]} />
            </label>
          </div>

          <div class="ab-row">
            <label class="ab-field">
              <span>Provider</span>
              <input type="text" name="provider" value={@new["provider"]} placeholder="anthropic" />
            </label>
            <label class="ab-field">
              <span>Model</span>
              <input type="text" name="model" value={@new["model"]} placeholder="claude-sonnet-5" />
            </label>
          </div>

          <label class="ab-field">
            <span>System prompt</span>
            <textarea name="system_prompt" rows="8">{@new["system_prompt"]}</textarea>
          </label>
          <label class="ab-field">
            <span>First user message</span>
            <textarea name="message" rows="3">{@new["message"]}</textarea>
          </label>

          <p class="ab-desc">
            A new agent starts as a draft with this prompt, so what you find here can be published the ordinary way.
          </p>
        </form>
        <:footer>
          <button type="button" phx-click="close_new">Cancel</button>
          <button type="submit" form="new-experiment" class="ab-primary">Create</button>
        </:footer>
      </.modal>
    </.shell>
    """
  end

  defp status_class("resolved"), do: "ok"
  defp status_class("abandoned"), do: "mute"
  defp status_class(_), do: "warn"
end

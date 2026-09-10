defmodule Atelier.Web.ChainIndexLive do
  @moduledoc """
  Every chain, and how many steps each one pins — and where a new one starts.

  A chain existed in the navigation before it had a list: you could reach one by
  knowing its key and not by looking. The index is what makes "which pipelines
  are there" answerable without reading the adapter.

  A new chain starts here with a key and its first step, as a draft. The rest
  of its steps are added on its own page, and it reaches production the way
  an agent does: through a change request.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.Chains
  alias Atelier.Definitions
  alias Atelier.Web.Paths

  @impl true
  def mount(_params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 1)
    actor = Atelier.Web.Router.actor_from_session(session)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       actor: actor,
       may_draft?: Actor.can?(actor, :draft),
       creating?: false,
       flash_note: nil,
       agents: Definitions.list_agents(),
       page_title: "Chains"
     )
     |> load()}
  end

  defp load(socket) do
    chains =
      Enum.map(Chains.list(), fn chain ->
        version = Chains.active_version(chain.key)

        %{
          key: chain.key,
          name: chain.name || chain.key,
          version: version && version.version,
          steps: (version && length(version.steps)) || 0,
          draft?: not is_nil(chain.draft_version_id)
        }
      end)

    assign(socket, chains: chains)
  end

  @impl true
  def handle_event("toggle_create", _params, socket),
    do: {:noreply, assign(socket, creating?: not socket.assigns.creating?, flash_note: nil)}

  def handle_event("create", params, socket) do
    attrs = %{
      "key" => params["key"],
      "name" => params["name"],
      "description" => params["description"],
      "steps" => [%{"agent_key" => params["agent_key"], "name" => params["step_name"]}]
    }

    case Chains.create(attrs, socket.assigns.actor) do
      {:ok, chain, _draft} ->
        {:noreply, push_navigate(socket, to: Paths.chain(socket.assigns.prefix, chain.key))}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not create the chain: #{explain(reason)}")}
    end
  end

  defp explain(:forbidden), do: "you do not have permission to draft"

  defp explain({:invalid_key, key}),
    do: "#{inspect(key)} is not a key — lower case, digits, and _ . : -"

  defp explain({:exists, key}), do: "a chain named #{key} already exists"
  defp explain(:no_steps), do: "a chain needs a first step"

  defp explain(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field}: #{Enum.join(messages, ", ")}" end)
  end

  defp explain(other), do: inspect(other)

  @impl true
  def render(assigns) do
    ~H"""
    <.shell title="Chains" subtitle="Pipelines that pin a version per step." prefix={@prefix} active={:chains}>
      <:actions>
        <a href={Paths.chain_traces(@prefix)} class="ab-button">Traces</a>
        <button :if={@may_draft?} phx-click="toggle_create" class="ab-primary">New chain</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@creating?} class="ab-card">
        <h2>New chain</h2>
        <p class="ab-desc" style="padding-left:0">
          Starts as a draft with one step. Add the rest on the chain's page, then open a
          change request to publish it.
        </p>
        <form phx-submit="create">
          <div class="ab-row">
            <label class="ab-field">
              <span>Key</span>
              <input name="key" required placeholder="e.g. release_notes" pattern="[a-z0-9][a-z0-9_.:\-]*" />
            </label>
            <label class="ab-field">
              <span>Name</span>
              <input name="name" placeholder="What it is called" />
            </label>
          </div>
          <label class="ab-field">
            <span>Description</span>
            <input name="description" placeholder="Requirements in, planned infrastructure out." />
          </label>
          <div class="ab-row">
            <label class="ab-field">
              <span>First step's agent</span>
              <select name="agent_key" required>
                <option value="">choose an agent</option>
                <option :for={agent <- @agents} value={agent.key}>{agent.name || agent.key}</option>
              </select>
            </label>
            <label class="ab-field">
              <span>First step's name</span>
              <input name="step_name" placeholder="optional" />
            </label>
          </div>
          <div class="ab-row">
            <button type="submit" class="ab-primary">Create draft</button>
            <button type="button" phx-click="toggle_create">Cancel</button>
          </div>
        </form>
      </div>

      <div :if={@chains == []} class="ab-card">
        <p class="ab-empty">
          No chains yet. A chain is a sequence of agents where each step is
          pinned to a version, so "which combination did we ship" has an answer.
        </p>
      </div>

      <div :if={@chains != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Chain</th>
              <th>Live</th>
              <th style="width: 5rem">Steps</th>
              <th style="width: 7rem"></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={chain <- @chains}>
              <td>
                <a href={Paths.chain(@prefix, chain.key)}>{chain.name}</a>
                <div class="ab-mono ab-desc">{chain.key}</div>
              </td>
              <td>
                <span :if={chain.version} class="ab-pill ok">v{chain.version}</span>
                <span :if={is_nil(chain.version)} class="ab-pill mute">none</span>
                <span :if={chain.draft?} class="ab-pill warn">draft</span>
              </td>
              <td class="ab-mono">{chain.steps}</td>
              <%!-- The chain and the agents its steps pin, at the versions they
              pin — a chain downloaded without them would land elsewhere as
              steps pointing at nothing. --%>
              <td style="white-space: nowrap">
                <a
                  :if={chain.version}
                  href={Paths.chain_bundle(@prefix, chain.key)}
                  class="ab-button"
                  title="Download this chain and its agents as a bundle"
                >
                  Download
                </a>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end
end

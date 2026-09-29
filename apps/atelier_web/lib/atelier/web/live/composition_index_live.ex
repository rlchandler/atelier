defmodule Atelier.Web.CompositionIndexLive do
  @moduledoc """
  Every composition, the pattern each one is, and where a new one starts.

  A composition existed in the navigation before it had a list: you could reach
  one by knowing its key and not by looking. The index is what makes "which
  arrangements are there" answerable without reading the adapter.

  A new one starts here with a key, a pattern and its first node, as a draft.
  The rest is added on its own page, and it reaches production the way an agent
  does: through a change request.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Definitions
  alias Atelier.Patterns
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
       patterns: Enum.map(Patterns.all(), &%{name: &1.name(), description: &1.description()}),
       page_title: "Compositions"
     )
     |> load()}
  end

  defp load(socket) do
    compositions =
      Enum.map(Compositions.list(), fn composition ->
        version = Compositions.active_version(composition.key)

        %{
          key: composition.key,
          name: composition.name || composition.key,
          pattern: composition.pattern,
          version: version && version.version,
          nodes: (version && length(Topology.nodes(version.topology))) || 0,
          draft?: not is_nil(composition.draft_version_id)
        }
      end)

    assign(socket, compositions: compositions)
  end

  @impl true
  def handle_event("toggle_create", _params, socket),
    do: {:noreply, assign(socket, creating?: not socket.assigns.creating?, flash_note: nil)}

  def handle_event("create", params, socket) do
    attrs = %{
      "key" => params["key"],
      "name" => params["name"],
      "description" => params["description"],
      "pattern" => params["pattern"],
      "authored" => [
        %{"agent_key" => params["agent_key"], "label" => params["node_label"]}
      ]
    }

    case Compositions.author(attrs, socket.assigns.actor) do
      {:ok, composition, _draft} ->
        {:noreply,
         push_navigate(socket, to: Paths.composition(socket.assigns.prefix, composition.key))}

      {:error, reason} ->
        {:noreply,
         assign(socket, flash_note: "Could not create the composition: #{explain(reason)}")}
    end
  end

  defp explain(:forbidden), do: "you do not have permission to draft"

  defp explain({:invalid_key, key}),
    do: "#{inspect(key)} is not a key — lower case, digits, and _ . : -"

  defp explain({:exists, key}), do: "a composition named #{key} already exists"
  defp explain(:nothing_authored), do: "a composition needs a first node"

  defp explain({:illegal_topology, problems}), do: Enum.join(problems, "; ")

  defp explain(%Ecto.Changeset{} = changeset), do: Atelier.Errors.sentence(changeset)

  defp explain(other), do: inspect(other)

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      title="Compositions"
      subtitle="Arrangements of agents, versioned as one thing."
      prefix={@prefix}
      active={:compositions}
    >
      <:actions>
        <button :if={@may_draft?} phx-click="toggle_create" class="ab-primary">
          New composition
        </button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@creating?} class="ab-card">
        <h2>New composition</h2>
        <p class="ab-desc" style="padding-left:0">
          Starts as a draft with one node. Add the rest on its own page, then open a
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
          <label class="ab-field">
            <span>Pattern</span>
            <select name="pattern" required>
              <option :for={pattern <- @patterns} value={pattern.name}>
                {pattern.name} — {pattern.description}
              </option>
            </select>
          </label>
          <div class="ab-row">
            <label class="ab-field">
              <span>First node's agent</span>
              <select name="agent_key" required>
                <option value="">choose an agent</option>
                <option :for={agent <- @agents} value={agent.key}>{agent.name || agent.key}</option>
              </select>
            </label>
            <label class="ab-field">
              <span>First node's label</span>
              <input name="node_label" placeholder="optional" />
            </label>
          </div>
          <div class="ab-row">
            <button type="submit" class="ab-primary">Create draft</button>
            <button type="button" phx-click="toggle_create">Cancel</button>
          </div>
        </form>
      </div>

      <div :if={@compositions == []} class="ab-card">
        <p class="ab-empty">
          No compositions yet. A composition is an arrangement of agents where each
          node is pinned to a version, so "which combination did we ship" has an answer.
        </p>
      </div>

      <div :if={@compositions != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Composition</th>
              <th style="width: 7rem">Pattern</th>
              <th>Live</th>
              <th style="width: 5rem">Nodes</th>
              <th style="width: 7rem"></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={composition <- @compositions}>
              <td>
                <a href={Paths.composition(@prefix, composition.key)}>{composition.name}</a>
                <div class="ab-mono ab-desc">{composition.key}</div>
              </td>
              <td class="ab-mono">{composition.pattern}</td>
              <td>
                <span :if={composition.version} class="ab-pill ok">v{composition.version}</span>
                <span :if={is_nil(composition.version)} class="ab-pill mute">none</span>
                <span :if={composition.draft?} class="ab-pill warn">draft</span>
              </td>
              <td class="ab-mono">{composition.nodes}</td>
              <%!-- The composition and the agents its nodes pin, at the
              versions they pin — one downloaded without them would land
              elsewhere as nodes pointing at nothing. --%>
              <td style="white-space: nowrap">
                <a
                  :if={composition.version}
                  href={Paths.composition_bundle(@prefix, composition.key)}
                  class="ab-button"
                  title="Download this composition and its agents as a bundle"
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

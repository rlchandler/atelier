defmodule Atelier.Web.AgentIndexLive do
  @moduledoc """
  Every agent the application can build, in one place.

  Before anything can be edited it has to be *seen*, and this is the one view
  of what an application's agents are made of. It is also where a new one
  starts — **New agent** opens the authoring form.

  Agents that exist in code but have never been adopted show as **unmanaged**,
  because a list that quietly omits them would be worse than no list: it would
  read as complete.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Web.Paths

  @impl true
  def mount(_params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 0)
    actor = Atelier.Web.Router.actor_from_session(session)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       page_title: "Agents",
       may_draft?: Atelier.Actor.can?(actor, :draft)
     )
     |> assign_agents()
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.Index, actor)}
  end

  defp assign_agents(socket) do
    agents =
      Definitions.list_agents()
      |> Enum.map(fn agent ->
        versions = Definitions.versions(agent)
        active = Enum.find(versions, &(&1.id == agent.active_version_id))

        %{
          key: agent.key,
          name: agent.name || agent.key,
          construction_path: agent.construction_path,
          authored?: agent.construction_path == "authored",
          version: active && active.version,
          version_count: length(versions),
          model: active && model_label(active),
          tool_count: active && tool_count(active),
          published_at: active && active.published_at
        }
      end)

    assign(socket, agents: agents)
  end

  @impl true
  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  @impl true
  def render(assigns) do
    ~H"""
    <.shell ai={assigns[:ai]} title="Agents" prefix={@prefix} active={:agents} subtitle="Everything this application can build.">
      <:actions>
        <a :if={@may_draft?} href={Paths.new_agent(@prefix)} class="ab-button ab-primary">New agent</a>
      </:actions>

      <div :if={@agents == []} class="ab-card">
        <p class="ab-empty">
          No agents adopted yet. Adopting records each code-defined agent as version 1,
          byte for byte, which changes no behaviour — it only makes the comparison possible.
        </p>
      </div>

      <div :if={@agents != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Agent</th>
              <th>Path</th>
              <th>Live</th>
              <th>Model</th>
              <th>Tools</th>
              <th>Versions</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={agent <- @agents}>
              <td>
                <a href={Paths.agent(@prefix, agent.key)}>{agent.name}</a>
                <div class="ab-mono" style="color: var(--ab-ink-2)">{agent.key}</div>
              </td>
              <td class="ab-mono">{agent.construction_path || "—"}</td>
              <td>
                <span :if={agent.version} class="ab-pill ok">v{agent.version}</span>
                <span :if={is_nil(agent.version) and agent.authored?} class="ab-pill warn">unpublished</span>
                <span :if={is_nil(agent.version) and not agent.authored?} class="ab-pill warn">unmanaged</span>
              </td>
              <td class="ab-mono">{agent.model || "—"}</td>
              <td class="ab-mono">{agent.tool_count || 0}</td>
              <td class="ab-mono">{agent.version_count}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end

  defp model_label(version) do
    with {:ok, definition} <- Definition.from_map(version.definition) do
      case definition.model do
        %{"provider" => provider, "model" => model} when is_binary(model) ->
          if provider, do: "#{provider}/#{model}", else: model

        _ ->
          "—"
      end
    else
      _ -> "—"
    end
  end

  defp tool_count(version) do
    case Definition.from_map(version.definition) do
      {:ok, definition} -> length(definition.tools)
      _ -> 0
    end
  end
end

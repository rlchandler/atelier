defmodule Atelier.Web.AgentIndexLive do
  @moduledoc """
  Every agent the application can build, in one place.

  Before anything can be edited it has to be *seen*, and this is the one view
  of what an application's agents are made of. It is also where a new one
  starts — **New agent** opens the authoring form.

  An agent with no live version says so rather than being left out, because a
  list that quietly omits one would be worse than no list: it would read as
  complete.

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

      <%!-- An empty database is almost always a deploy whose migrations have
      not run, and reading it as "an install with no agents" sends somebody
      looking in the wrong place. Say which, and say what puts agents here. --%>
      <div :if={@agents == []} class="ab-card">
        <p class="ab-empty">
          No agents in this database. Agents arrive with a migration that imports them,
          so an empty list on a fresh deploy usually means migrations have not run yet.
          Otherwise, <a href={Paths.new_agent(@prefix)}>write one</a>.
        </p>
      </div>

      <div :if={@agents != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <%!-- `table-layout: fixed` splits the width evenly, and an agent
            key is the one column here with a long unbreakable value in it. Left
            to share equally it wrapped mid-token: "infra_build:co st-estimator". --%>
            <tr>
              <th style="width: 26%">Agent</th>
              <th>Path</th>
              <th style="width: 5rem">Live</th>
              <th>Model</th>
              <th style="width: 4rem">Tools</th>
              <th style="width: 5rem">Versions</th>
              <th style="width: 7rem"></th>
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
                <span :if={is_nil(agent.version) and not agent.authored?} class="ab-pill warn">no live version</span>
              </td>
              <td class="ab-mono">{agent.model || "—"}</td>
              <td class="ab-mono">{agent.tool_count || 0}</td>
              <td class="ab-mono">{agent.version_count}</td>
              <%!-- One agent on its own, with the contracts it names, so
              handing somebody a single agent does not mean handing them the
              whole database. --%>
              <td style="white-space: nowrap">
                <a
                  :if={agent.version}
                  href={Paths.agent_bundle(@prefix, agent.key)}
                  class="ab-button"
                  title="Download this agent as a bundle"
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

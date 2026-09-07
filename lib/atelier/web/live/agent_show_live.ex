defmodule Atelier.Web.AgentShowLive do
  @moduledoc """
  One agent's complete resolved definition, plus its version history.

  "Complete" is the requirement worth holding to. A page that shows the prompt
  but not the tool set, or the model but not the fallbacks, sends the reader back
  to the source to answer the obvious next question — which is the situation this
  exists to end.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Definitions.Show
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"agent_key" => key}, session, socket) do
    # `/:agent_key` is one segment past the mount point; `/:agent_key/versions`
    # is two.
    depth = if socket.assigns.live_action == :versions, do: 2, else: 1
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth)
    actor = Atelier.Web.Router.actor_from_session(session)
    socket = assign(socket, actor: actor, rt: nil, cases: [], fixtures: [], subject: nil)
    socket = Atelier.Web.Assistant.attach(socket, Atelier.Assistant.Surfaces.Agent, actor)

    case Definitions.get_agent_by_key(key) do
      nil ->
        {:ok,
         socket
         |> assign(prefix: prefix, page_title: key, agent: nil, key: key)
         |> assign(definition: nil, versions: [], active: nil)}

      agent ->
        versions = Definitions.versions(agent)
        active = Enum.find(versions, &(&1.id == agent.active_version_id))

        definition =
          case active && Definition.from_map(active.definition) do
            {:ok, definition} -> definition
            _ -> nil
          end

        {:ok,
         assign(socket,
           prefix: prefix,
           key: key,
           page_title: agent.name || agent.key,
           agent: agent,
           subject: Subject.agent(agent),
           cases: Tests.list(agent.id),
           fixtures: Fixtures.list(agent.id),
           versions: versions,
           active: active,
           definition: definition
         )}
    end
  end

  # Against the live version, exactly as stored. The same dialog the draft
  # editor opens, with a different target — which is the whole idea.
  @impl true
  def handle_event("open_run_tests", _params, socket) do
    targets = if socket.assigns.active, do: [Targets.for_version(socket.assigns.active)], else: []

    {:noreply,
     RunModal.open(socket,
       tab: if(socket.assigns.cases == [], do: :fixture, else: :cases),
       case_ids: Enum.map(socket.assigns.cases, & &1.id),
       targets: Enum.reject(targets, &is_nil/1)
     )}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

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
    <.shell ai={assigns[:ai]}
      title={title(assigns)}
      subtitle={@live_action == :show && @agent && @agent.description}
      prefix={@prefix}
      agent_key={@agent && @key}
      active={if @live_action == :versions, do: :versions, else: :agents}
    >
      <:title_suffix :if={@live_action == :show && @agent}>{@key}</:title_suffix>

      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> /
        <a :if={@live_action == :versions} href={Paths.agent(@prefix, @key)}>
          {agent_display_name(@key)}
        </a>
        <span :if={@live_action == :show}>{agent_display_name(@key)}</span>
        {if @live_action == :versions, do: "/ Versions"}
      </:breadcrumb>

      <:actions>
        <button :if={@agent && @active && @live_action == :show} phx-click="open_run_tests">Run Tests</button>
        <a
          :if={@agent && @live_action == :show && (@active || @agent.draft_version_id)}
          href={Paths.new_agent(@prefix, @key)}
          class="ab-button"
        >
          Duplicate
        </a>
      </:actions>

      <.runtime_prompt_notice :if={@live_action == :show} definition={@definition} />

      <div :if={is_nil(@agent)} class="ab-card">
        <p class="ab-empty">
          <span class="ab-mono">{@key}</span>
          has not been adopted. It still builds from code — adopting records that
          code definition as version 1 so the two can be compared.
        </p>
      </div>

      <div :if={@agent && is_nil(@active) && @live_action == :show} class="ab-card">
        <h2>Not yet published</h2>
        <p class="ab-empty">
          <span class="ab-mono">{@key}</span>
          was authored in the builder and has no live version. Its draft can be edited
          and run; publishing it goes through a change request. Production runs it only
          where this application resolves its key.
        </p>
        <p :if={@agent.draft_version_id}>
          <a href={Paths.draft(@prefix, @key)} class="ab-button ab-primary">Open the draft</a>
        </p>
      </div>

      <div :if={@definition && @live_action == :show}>
        <Show.summary definition={@definition} prefix={@prefix}>
          <:meta>
            <h2>Live version</h2>
            <dl class="ab-kv">
              <dt>Version</dt>
              <dd>
                <span class="ab-pill ok">v{@active.version}</span>
                <span class="ab-mono">{String.slice(@active.content_hash, 0, 12)}</span>
              </dd>
              <dt>Origin</dt>
              <dd class="ab-mono">{@active.origin}</dd>
              <dt>Published</dt>
              <dd class="ab-mono">{@active.published_at || "—"}</dd>
              <dt>Format</dt>
              <dd class="ab-mono">v{@active.format_version}</dd>
            </dl>
          </:meta>
        </Show.summary>

        <Show.definition definition={@definition} prefix={@prefix} except={[:model, :tools]} />
      </div>

      <RunModal.run_modal
        :if={@rt}
        rt={@rt}
        subject={@subject}
        actor={@actor}
        cases={@cases}
        fixtures={@fixtures}
        runs_href={Paths.runs(@prefix, @key)}
        new_fixture_href={Paths.new_fixture(@prefix, @key)}
      />

      <div :if={@versions != [] && @live_action == :versions} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Version</th>
              <th>Status</th>
              <th>Origin</th>
              <th>Content</th>
              <th>Changelog</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={version <- @versions}>
              <td>
                <a href={Paths.version(@prefix, @key, version.version)}>v{version.version}</a>
              </td>
              <td><span class={"ab-pill #{status_class(version.status)}"}>{version.status}</span></td>
              <td class="ab-mono">{version.origin}</td>
              <td class="ab-mono">{String.slice(version.content_hash, 0, 12)}</td>
              <td><span class="ab-clamp" title={version.changelog}>{version.changelog}</span></td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end

  defp title(%{live_action: :versions}), do: "Versions"
  defp title(%{agent: nil, key: key}), do: key
  defp title(%{agent: agent}), do: agent.name || agent.key

  defp status_class("published"), do: "ok"
  defp status_class("retired"), do: "mute"
  defp status_class(_), do: "warn"
end

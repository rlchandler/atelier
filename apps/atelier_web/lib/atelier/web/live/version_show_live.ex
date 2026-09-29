defmodule Atelier.Web.VersionShowLive do
  @moduledoc """
  One frozen version, exactly as it was stored.

  A version is evidence. This page renders it from the stored definition rather
  than from anything recomputed, so what you read here is what was recorded —
  including the content hash, which is what an approval will eventually bind to.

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
  def mount(%{"agent_key" => key, "version" => version}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 3)
    parsed = String.to_integer(version)

    record = Definitions.get_version(key, parsed)
    agent = Definitions.get_agent_by_key(key)

    definition =
      case record && Definition.from_map(record.definition) do
        {:ok, definition} -> definition
        _ -> nil
      end

    {:ok,
     socket
     |> testing_assigns(session, agent)
     |> assign(
       prefix: prefix,
       key: key,
       version: parsed,
       record: record,
       definition: definition,
       page_title: "#{key} v#{parsed}"
     )}
  rescue
    ArgumentError ->
      {:ok,
       socket
       |> testing_assigns(session, nil)
       |> assign(
         prefix: Paths.prefix(Map.fetch!(session, "atelier_path"), 3),
         key: key,
         version: version,
         record: nil,
         definition: nil,
         page_title: key
       )}
  end

  # What the run dialog needs: who is asking, and this agent's cases and
  # fixtures. A version page is read-only in every other respect.
  defp testing_assigns(socket, session, agent) do
    socket
    |> Atelier.Web.Assistant.attach(
      Atelier.Assistant.Surfaces.Agent,
      Atelier.Web.Router.actor_from_session(session)
    )
    |> assign(
      actor: Atelier.Web.Router.actor_from_session(session),
      rt: nil,
      subject: agent && Subject.agent(agent),
      cases: (agent && Tests.list(agent.id)) || [],
      fixtures: (agent && Fixtures.list(agent.id)) || []
    )
  end

  # Against this frozen version, so "does v3 still pass" has an answer without
  # opening a draft or leaving the page.
  @impl true
  def handle_event("open_run_tests", _params, socket) do
    targets = if socket.assigns.record, do: [Targets.for_version(socket.assigns.record)], else: []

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
    <.shell ai={assigns[:ai]} title={"v#{@version}"} prefix={@prefix} agent_key={@key} active={:versions}>
      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> /
        <a href={Paths.agent(@prefix, @key)}>{agent_display_name(@key)}</a> / v{@version}
      </:breadcrumb>

      <:actions>
        <button :if={@record && @subject} phx-click="open_run_tests">Run Tests</button>
      </:actions>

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

      <div :if={is_nil(@record)} class="ab-card">
        <p class="ab-empty">No such version.</p>
      </div>

      <div :if={@record}>
        <Show.summary definition={@definition} prefix={@prefix}>
          <:meta>
            <h2>Provenance</h2>
            <dl class="ab-kv">
              <dt>Status</dt>
              <dd class="ab-mono">{@record.status}</dd>
              <dt>Origin</dt>
              <dd class="ab-mono">{@record.origin}</dd>
              <dt>Content hash</dt>
              <dd class="ab-mono">{@record.content_hash}</dd>
              <dt :if={@record.source_environment}>Transferred from</dt>
              <dd :if={@record.source_environment} class="ab-mono">
                {@record.source_environment} v{@record.source_version}
              </dd>
              <dt>Recorded</dt>
              <dd class="ab-mono">{@record.inserted_at}</dd>
              <dt :if={@record.changelog}>Changelog</dt>
              <dd :if={@record.changelog}>{@record.changelog}</dd>
            </dl>
          </:meta>
        </Show.summary>

        <Show.definition :if={@definition} definition={@definition} prefix={@prefix} except={[:model, :tools]} />
      </div>
    </.shell>
    """
  end
end

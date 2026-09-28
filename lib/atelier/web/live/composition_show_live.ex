defmodule Atelier.Web.CompositionShowLive do
  @moduledoc """
  A composition end to end: which agents, related how, at which versions.

  The version column is the part worth looking at. Each node is pinned, so this
  page answers "what is actually running" rather than "what would run if every
  agent were current" — and it shows when a node's agent has moved on since the
  composition was published, which is the state most likely to surprise
  somebody.

  This is the live arrangement. Changing it happens on the draft screen
  (`Atelier.Web.CompositionDraftLive`), and reaches production through a change
  request, the way an agent's prompt does.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.ChangeRequests
  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Fixtures
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Compositions.View
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"composition_key" => key}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 2)
    actor = Atelier.Web.Router.actor_from_session(session)

    # The session's path is the one the *live session* was first loaded on, and
    # a `push_navigate` within it never updates that — so a screen reached by
    # one would compute its prefix from another screen's depth and drop a
    # segment from every link. Recomputed from the live URL on every
    # navigation, which includes the one that follows mount.
    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       key: key,
       page_title: key,
       flash_note: nil,
       actor: actor,
       may_draft?: Actor.can?(actor, :draft),
       rt: nil
     )
     |> load()
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.Composition, actor)}
  end

  defp put_prefix(_params, uri, socket),
    do: {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, 2))}

  defp load(socket) do
    key = socket.assigns.key
    composition = Compositions.get(key)
    version = composition && Compositions.active_version(key)
    draft = composition && Compositions.draft(composition)
    subject = composition && Subject.composition(composition)

    assign(socket,
      composition: composition,
      subject: subject,
      version: version,
      draft: draft,
      versions:
        (composition && Enum.reject(Compositions.versions(composition), &(&1.status == "draft"))) ||
          [],
      nodes: View.annotate(version),
      open_request: composition && open_request(subject),
      cases: (subject && Tests.list(subject)) || [],
      fixtures: (subject && Fixtures.list(subject)) || [],
      last_test_run: (subject && subject |> Tests.list_runs(limit: 1) |> List.first()) || nil
    )
  end

  defp open_request(subject) do
    subject
    |> ChangeRequests.list_for()
    |> Enum.find(&Atelier.Schema.ChangeRequest.open?/1)
  end

  # Against the live version, through the same dialog an agent's page opens. A
  # composition test runs the engine production runs.
  @impl true
  def handle_event("open_run_tests", _params, socket) do
    {:noreply,
     RunModal.open(socket,
       tab: if(socket.assigns.cases == [], do: :fixture, else: :cases),
       case_ids: Enum.map(socket.assigns.cases, & &1.id),
       targets: Targets.for_composition(socket.assigns.composition)
     )}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  # Opening a draft is going to the draft: the screen that edits it is the one
  # to land on.
  def handle_event("open_draft", _params, socket) do
    case Compositions.open_draft(socket.assigns.composition, socket.assigns.actor) do
      {:ok, _draft} ->
        {:noreply,
         push_navigate(socket,
           to: Paths.composition_draft(socket.assigns.prefix, socket.assigns.key)
         )}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not open a draft: #{explain(reason)}")}
    end
  end

  defp explain(:forbidden), do: "you do not have permission to draft"

  defp explain(:no_active_version),
    do: "this composition has nothing published to draft from"

  defp explain(other), do: inspect(other)

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info(_message, socket), do: {:noreply, socket}

  @doc false
  def assistant_reload(socket), do: load(socket)

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      ai={assigns[:ai]}
      title={(@composition && (@composition.name || @composition.key)) || @key}
      subtitle={@composition && @composition.description}
      prefix={@prefix}
      active={:compositions}
      subject={@composition && {:composition, @key}}
    >
      <:breadcrumb>
        <a href={Paths.compositions(@prefix)}>Compositions</a> / {(@composition &&
          (@composition.name || @composition.key)) || @key}
      </:breadcrumb>

      <:title_meta>
        <span :if={@composition} class="ab-pill mute">{@composition.pattern}</span>
        <span :if={@version} class="ab-pill ok">v{@version.version}</span>
        <span :if={@composition && is_nil(@version)} class="ab-pill mute">never published</span>
      </:title_meta>

      <:actions>
        <button :if={@version} phx-click="open_run_tests">Run Tests</button>
        <button
          :if={@composition && is_nil(@draft) && @version && @may_draft?}
          phx-click="open_draft"
          class="ab-primary"
        >
          Open Draft
        </button>
        <a :if={@draft} href={Paths.composition_draft(@prefix, @key)} class="ab-button ab-primary">
          Draft
        </a>
        <a
          :if={@open_request}
          href={Paths.composition_change(@prefix, @key, @open_request.id)}
          class="ab-button"
        >
          Review Change Request
        </a>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <RunModal.run_modal
        :if={@rt}
        rt={@rt}
        subject={@subject}
        actor={@actor}
        cases={@cases}
        fixtures={@fixtures}
        runs_href={Paths.testing(@prefix, :composition, @key, ["runs"])}
        new_fixture_href={Paths.testing(@prefix, :composition, @key, ["fixtures", "new"])}
      />

      <div :if={is_nil(@composition)} class="ab-card">
        <p class="ab-empty">No composition under <span class="ab-mono">{@key}</span>.</p>
      </div>

      <div :if={@composition && is_nil(@version)} class="ab-card">
        <p :if={@draft} class="ab-empty">
          Nothing is published yet. The draft is where this composition is being
          written; a change request publishes it.
        </p>
        <p :if={is_nil(@draft)} class="ab-empty">
          This composition has no versions at all. Its draft was discarded before it
          was ever published; there is nothing to run and nothing to draft from.
        </p>
      </div>

      <div :if={@version} class="ab-card">
        <h2>Live</h2>
        <dl class="ab-kv">
          <dt>Version</dt>
          <dd><span class="ab-pill ok">v{@version.version}</span></dd>
          <dt>Pattern</dt>
          <dd class="ab-mono">{@version.pattern}</dd>
          <dt>Content</dt>
          <dd class="ab-mono">{String.slice(@version.content_hash, 0, 12)}</dd>
          <dt>Nodes</dt>
          <dd class="ab-mono">{length(Topology.nodes(@version.topology))}</dd>
          <dt :if={@version.supplied != []}>The run supplies</dt>
          <dd :if={@version.supplied != []} class="ab-mono">
            {Enum.join(@version.supplied, ", ")}
          </dd>
          <dt :if={@draft}>Draft</dt>
          <dd :if={@draft}>
            <a href={Paths.composition_draft(@prefix, @key)}>v{@draft.version}, open</a>
          </dd>
        </dl>
        <p class="ab-empty">
          Each node is pinned to an agent version. Publishing a node's agent does not
          change this composition; republishing it does.
        </p>
      </div>

      <div :if={@nodes != []} class="ab-card ab-scroll">
        <h2>Nodes, in run order</h2>
        <View.nodes_table nodes={@nodes} prefix={@prefix} editable={false} />
        <p
          :if={is_nil(@draft) && @may_draft?}
          class="ab-desc"
          style="padding-left:0;margin-top:.6rem"
        >
          To add, remove, reorder or reconfigure a node, open a draft.
        </p>
      </div>

      <div :if={@composition} class="ab-card">
        <h2>Testing</h2>
        <p class="ab-desc">
          A composition is tested end to end, through the engine production drives: a
          fixture is the run's input, a case says what has to be true of the answer.
        </p>
        <dl class="ab-kv">
          <dt>Fixtures</dt>
          <dd>
            <a href={Paths.testing(@prefix, :composition, @key, ["fixtures"])}>
              {length(@fixtures)} fixture(s)
            </a>
          </dd>
          <dt>Test cases</dt>
          <dd>
            <a href={Paths.testing(@prefix, :composition, @key, ["cases"])}>
              {length(@cases)} case(s)
            </a>
          </dd>
          <dt>Last suite run</dt>
          <dd>
            <span :if={is_nil(@last_test_run)} class="ab-empty">none yet</span>
            <a :if={@last_test_run} href={Paths.testing(@prefix, :composition, @key, ["runs"])}>
              <span class={"ab-pill #{if @last_test_run.failed == 0, do: "ok", else: "err"}"}>
                {@last_test_run.passed}/{@last_test_run.total} passed
              </span>
              <span :if={@last_test_run.partial} class="ab-pill warn">partial</span>
            </a>
          </dd>
          <dt>Change requests</dt>
          <dd><a href={Paths.composition_changes(@prefix, @key)}>Change Requests</a></dd>
        </dl>
      </div>

      <div :if={@versions != []} class="ab-card ab-scroll">
        <h2>History</h2>
        <table>
          <thead>
            <tr>
              <th>Version</th>
              <th>Status</th>
              <th>Content</th>
              <th>Changelog</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={version <- @versions}>
              <td class="ab-mono">v{version.version}</td>
              <td>
                <span class={"ab-pill #{if version.status == "published", do: "ok", else: "warn"}"}>
                  {version.status}
                </span>
                <span :if={@version && version.id == @version.id} class="ab-pill ok">live</span>
              </td>
              <td class="ab-mono">{String.slice(version.content_hash, 0, 12)}</td>
              <td>{version.changelog}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end
end

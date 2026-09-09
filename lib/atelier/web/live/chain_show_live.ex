defmodule Atelier.Web.ChainShowLive do
  @moduledoc """
  A chain end to end: which agents, in what order, at which versions.

  The version column is the part worth looking at. Each step is pinned, so this
  page answers "what is actually running" rather than "what would run if every
  step were current" — and it shows when a step's agent has moved on since the
  chain was published, which is the state most likely to surprise someone.

  This is the live chain. Changing it happens on the draft screen
  (`Atelier.Web.ChainDraftLive`), and reaches production through a change
  request, the way an agent's prompt does.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.ChangeRequests
  alias Atelier.Chains
  alias Atelier.Fixtures
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Chains.View
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"chain_key" => key}, session, socket) do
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
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.Chain, actor)}
  end

  defp put_prefix(_params, uri, socket),
    do: {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, 2))}

  defp load(socket) do
    key = socket.assigns.key
    chain = Chains.get(key)
    version = chain && Chains.active_version(key)
    draft = chain && Chains.draft(chain)
    subject = chain && Subject.chain(chain)

    assign(socket,
      chain: chain,
      subject: subject,
      version: version,
      draft: draft,
      versions: (chain && Enum.reject(Chains.versions(chain), &(&1.status == "draft"))) || [],
      steps: View.annotate(version),
      open_request: chain && open_request(subject),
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

  # Against the live chain version, through the same dialog an agent's page
  # opens. A chain test runs the runner production runs.
  @impl true
  def handle_event("open_run_tests", _params, socket) do
    {:noreply,
     RunModal.open(socket,
       tab: if(socket.assigns.cases == [], do: :fixture, else: :cases),
       case_ids: Enum.map(socket.assigns.cases, & &1.id),
       targets: Targets.for_chain(socket.assigns.chain)
     )}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  # Opening a draft is going to the draft: the screen that edits it is the
  # one to land on.
  def handle_event("open_draft", _params, socket) do
    case Chains.open_draft(socket.assigns.chain, socket.assigns.actor) do
      {:ok, _draft} ->
        {:noreply,
         push_navigate(socket, to: Paths.chain_draft(socket.assigns.prefix, socket.assigns.key))}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not open a draft: #{explain(reason)}")}
    end
  end

  defp explain(:forbidden), do: "you do not have permission to draft"
  defp explain(:no_active_version), do: "this chain has nothing published to draft from"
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
      title={(@chain && (@chain.name || @chain.key)) || @key}
      subtitle={@chain && @chain.description}
      prefix={@prefix}
      active={:chains}
      subject={@chain && {:chain, @key}}
    >
      <:breadcrumb>
        <a href={Paths.chains(@prefix)}>Chains</a> / {(@chain && (@chain.name || @chain.key)) || @key}
      </:breadcrumb>

      <:title_meta>
        <span :if={@version} class="ab-pill ok">v{@version.version}</span>
        <span :if={@chain && is_nil(@version)} class="ab-pill mute">never published</span>
      </:title_meta>

      <:actions>
        <button :if={@version} phx-click="open_run_tests">Run Tests</button>
        <button :if={@chain && is_nil(@draft) && @version && @may_draft?} phx-click="open_draft" class="ab-primary">
          Open Draft
        </button>
        <a :if={@draft} href={Paths.chain_draft(@prefix, @key)} class="ab-button ab-primary">Draft</a>
        <a :if={@open_request} href={Paths.chain_change(@prefix, @key, @open_request.id)} class="ab-button">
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
        runs_href={Paths.testing(@prefix, :chain, @key, ["runs"])}
        new_fixture_href={Paths.testing(@prefix, :chain, @key, ["fixtures", "new"])}
      />

      <div :if={is_nil(@chain)} class="ab-card">
        <p class="ab-empty">No chain under <span class="ab-mono">{@key}</span>.</p>
      </div>

      <div :if={@chain && is_nil(@version)} class="ab-card">
        <p :if={@draft} class="ab-empty">
          Nothing is published yet. The draft is where this chain is being written;
          a change request publishes it.
        </p>
        <p :if={is_nil(@draft)} class="ab-empty">
          This chain has no versions at all. Its draft was discarded before it was
          ever published; there is nothing to run and nothing to draft from.
        </p>
      </div>

      <div :if={@version} class="ab-card">
        <h2>Live</h2>
        <dl class="ab-kv">
          <dt>Version</dt>
          <dd><span class="ab-pill ok">v{@version.version}</span></dd>
          <dt>Content</dt>
          <dd class="ab-mono">{String.slice(@version.content_hash, 0, 12)}</dd>
          <dt>Steps</dt>
          <dd class="ab-mono">{length(@version.steps)}</dd>
          <dt :if={@draft}>Draft</dt>
          <dd :if={@draft}>
            <a href={Paths.chain_draft(@prefix, @key)}>v{@draft.version}, open</a>
          </dd>
        </dl>
        <p class="ab-empty">
          Each step is pinned to an agent version. Publishing a step's agent does not
          change this chain; republishing the chain does.
        </p>
      </div>

      <div :if={@steps != []} class="ab-card ab-scroll">
        <h2>Steps, in run order</h2>
        <View.steps_table steps={@steps} prefix={@prefix} editable={false} />
        <p :if={is_nil(@draft) && @may_draft?} class="ab-desc" style="padding-left:0;margin-top:.6rem">
          To add, remove, reorder or reconfigure a step, open a draft.
        </p>
      </div>

      <div :if={@chain} class="ab-card">
        <h2>Testing</h2>
        <p class="ab-desc">
          A chain is tested end to end, through the runner production drives: a
          fixture is the first step's input and the context every step reads, a
          case says what has to be true of the last step's answer.
        </p>
        <dl class="ab-kv">
          <dt>Fixtures</dt>
          <dd><a href={Paths.testing(@prefix, :chain, @key, ["fixtures"])}>{length(@fixtures)} fixture(s)</a></dd>
          <dt>Test cases</dt>
          <dd><a href={Paths.testing(@prefix, :chain, @key, ["cases"])}>{length(@cases)} case(s)</a></dd>
          <dt>Last suite run</dt>
          <dd>
            <span :if={is_nil(@last_test_run)} class="ab-empty">none yet</span>
            <a :if={@last_test_run} href={Paths.testing(@prefix, :chain, @key, ["runs"])}>
              <span class={"ab-pill #{if @last_test_run.failed == 0, do: "ok", else: "err"}"}>
                {@last_test_run.passed}/{@last_test_run.total} passed
              </span>
              <span :if={@last_test_run.partial} class="ab-pill warn">partial</span>
            </a>
          </dd>
          <dt>Change requests</dt>
          <dd><a href={Paths.chain_changes(@prefix, @key)}>Change Requests</a></dd>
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

defmodule Atelier.Web.CompositionDraftLive do
  @moduledoc """
  A composition's draft: where its nodes are added, removed, reordered and
  reconfigured, on a screen of its own the way an agent's draft is.

  Arriving here opens a draft from the live version if none is open. Every edit
  saves to the draft at once; the suite can run against it; and the way out is
  a change request somebody else approves. Nothing here publishes: which node
  reads which other node's output is the entire structure of a composition, so
  a change to it is a change to production behaviour, and it is reviewed like
  one.

  The screen knows four operations — add, remove, move, settings — and nothing
  about any pattern's shape. Each one is handed to the pattern, which owns what
  the operation means for the arrangement it allows.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.ChangeRequests
  alias Atelier.Compositions
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Compositions.View
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"composition_key" => key}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 3)
    actor = Atelier.Web.Router.actor_from_session(session)

    socket = attach_hook(socket, :atelier_prefix, :handle_params, &put_prefix/3)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       key: key,
       page_title: "Draft · #{key}",
       flash_note: nil,
       actor: actor,
       may_draft?: Actor.can?(actor, :draft),
       rt: nil,
       editing: nil,
       adding?: false,
       connecting?: false,
       proposing?: false
     )
     |> load()
     |> maybe_auto_open_draft()
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.Composition, actor)}
  end

  defp put_prefix(_params, uri, socket),
    do: {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, 3))}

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
      authored: (draft && Compositions.authored(draft)) || [],
      draft_nodes: View.annotate(draft),
      draft_edges: View.edges(draft),
      agents: Definitions.list_agents(),
      open_request: composition && open_request(subject),
      cases: (subject && Tests.list(subject)) || [],
      fixtures: (subject && Fixtures.list(subject)) || []
    )
  end

  # The screen is the draft, so reaching it opens one — from the live version,
  # when there is one to open from.
  defp maybe_auto_open_draft(socket) do
    composition = socket.assigns.composition

    if connected?(socket) and is_nil(socket.assigns.draft) and socket.assigns.may_draft? and
         not is_nil(composition) and not is_nil(composition.active_version_id) do
      case Compositions.open_draft(composition, socket.assigns.actor) do
        {:ok, _draft} -> load(socket)
        _ -> socket
      end
    else
      socket
    end
  end

  defp open_request(subject) do
    subject
    |> ChangeRequests.list_for()
    |> Enum.find(&Atelier.Schema.ChangeRequest.open?/1)
  end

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

  def handle_event("open_draft", _params, socket) do
    case Compositions.open_draft(socket.assigns.composition, socket.assigns.actor) do
      {:ok, _draft} ->
        {:noreply, socket |> load() |> assign(flash_note: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not open a draft: #{explain(reason)}")}
    end
  end

  def handle_event("discard", _params, socket) do
    case Compositions.discard_draft(socket.assigns.composition, socket.assigns.actor) do
      {:ok, _composition} ->
        {:noreply,
         socket
         |> put_flash(:info, "Draft discarded.")
         |> push_navigate(to: Paths.composition(socket.assigns.prefix, socket.assigns.key))}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not discard: #{explain(reason)}")}
    end
  end

  def handle_event("toggle_add", _params, socket),
    do: {:noreply, assign(socket, adding?: not socket.assigns.adding?, flash_note: nil)}

  def handle_event("add_node", %{"agent_key" => agent_key} = params, socket) do
    if Enum.any?(socket.assigns.agents, &(&1.key == agent_key)) do
      socket
      |> edit(
        :add,
        %{"agent_key" => agent_key, "label" => params["label"]},
        "Added #{agent_key} to the draft."
      )
      |> then(fn {:noreply, socket} -> {:noreply, assign(socket, adding?: false)} end)
    else
      {:noreply, assign(socket, flash_note: "Pick an agent the builder knows about.")}
    end
  end

  def handle_event("remove_node", %{"position" => position}, socket) do
    edit(socket, :remove, %{"position" => index(position)}, "Removed the node from the draft.")
  end

  def handle_event("move", %{"position" => position, "direction" => direction}, socket) do
    edit(
      socket,
      :move,
      %{
        "position" => index(position),
        "direction" => if(direction == "up", do: :up, else: :down)
      },
      nil
    )
  end

  def handle_event("edit_node", %{"position" => position}, socket),
    do: {:noreply, assign(socket, editing: index(position), flash_note: nil)}

  def handle_event("close_modal", _params, socket), do: {:noreply, assign(socket, editing: nil)}

  def handle_event("save_node", %{"position" => position} = params, socket) do
    socket
    |> edit(:settings, Map.put(params, "position", index(position)), "Node saved to the draft.")
    |> then(fn {:noreply, socket} -> {:noreply, assign(socket, editing: nil)} end)
  end

  def handle_event("toggle_edges", _params, socket),
    do: {:noreply, assign(socket, connecting?: not socket.assigns.connecting?, flash_note: nil)}

  def handle_event("connect", %{"from" => from, "to" => to} = params, socket) do
    if from == "" or to == "" do
      {:noreply, assign(socket, flash_note: "Pick both ends of the edge.")}
    else
      socket
      |> edit(:connect, params, "Connected them in the draft.")
      |> then(fn {:noreply, socket} -> {:noreply, assign(socket, connecting?: false)} end)
    end
  end

  def handle_event("disconnect", %{"from" => from, "to" => to}, socket) do
    edit(socket, :disconnect, %{"from" => from, "to" => to}, "Removed the edge from the draft.")
  end

  def handle_event("toggle_propose", _params, socket),
    do: {:noreply, assign(socket, proposing?: not socket.assigns.proposing?, flash_note: nil)}

  def handle_event("propose", %{"title" => title}, socket) do
    composition = Compositions.get(socket.assigns.key)

    case ChangeRequests.open(composition, socket.assigns.actor, %{title: title}) do
      {:ok, change_request} ->
        attach_evidence(change_request, socket)

        {:noreply,
         socket
         |> load()
         |> assign(
           proposing?: false,
           flash_note: "Opened a change request. Somebody else has to approve it before it ships."
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket, flash_note: "Could not open a change request: #{explain(reason)}")}
    end
  end

  # The most recent full suite run against this exact draft stands as the
  # request's evidence, so a reviewer sees what was verified rather than having
  # to take it on trust.
  defp attach_evidence(change_request, socket) do
    hash = socket.assigns.draft && socket.assigns.draft.content_hash

    socket.assigns.subject
    |> Tests.list_runs(limit: 10)
    |> Enum.find(&(&1.partial == false and &1.definition_hash == hash))
    |> case do
      nil -> :ok
      test_run -> ChangeRequests.attach_test_run(change_request, test_run.id)
    end
  end

  # Every edit is the same shape: take the draft's authored form, hand one
  # operation to the pattern, save what comes back.
  defp edit(socket, operation, params, note) do
    with {:ok, draft} <- Compositions.open_draft(socket.assigns.composition, socket.assigns.actor),
         authored = Compositions.authored(draft),
         edited = Compositions.edit(draft.pattern, authored, operation, params),
         {:ok, _draft} <- Compositions.save_draft(draft, edited, socket.assigns.actor) do
      {:noreply, socket |> load() |> assign(flash_note: note)}
    else
      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not change the draft: #{explain(reason)}")}
    end
  end

  defp index(value) when is_integer(value), do: value
  defp index(value) when is_binary(value), do: String.to_integer(value)

  defp explain(:forbidden), do: "you do not have permission to draft"

  defp explain(:no_active_version),
    do: "this composition has nothing published to draft from"

  defp explain({:proposed, _id}),
    do:
      "a change request proposes this draft — withdraw it first, or discarding " <>
        "would leave the request proposing something that no longer exists"

  defp explain(:no_draft), do: "there is no draft to propose"
  defp explain({:illegal_topology, problems}), do: Enum.join(problems, "; ")
  defp explain({:not_a_draft, status}), do: "that version is #{status}, not a draft"
  defp explain(%Ecto.Changeset{} = changeset), do: Atelier.Errors.sentence(changeset)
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
      title={"Draft · " <> ((@composition && (@composition.name || @composition.key)) || @key)}
      prefix={@prefix}
      active={:draft}
      subject={@composition && {:composition, @key}}
    >
      <:breadcrumb>
        <a href={Paths.compositions(@prefix)}>Compositions</a> /
        <a href={Paths.composition(@prefix, @key)}>
          {(@composition && (@composition.name || @composition.key)) || @key}
        </a> / Draft
      </:breadcrumb>

      <:title_meta>
        <span :if={@draft} class="ab-pill warn">draft v{@draft.version}</span>
        <span :if={@version} class="ab-pill mute">live is v{@version.version}</span>
        <span :if={@composition && is_nil(@version)} class="ab-pill mute">never published</span>
      </:title_meta>

      <:actions>
        <button :if={@draft} phx-click="open_run_tests">Run Tests</button>
        <button
          :if={@draft && @may_draft? && is_nil(@open_request)}
          phx-click="toggle_propose"
          class="ab-primary"
        >
          Open Change Request
        </button>
        <a
          :if={@open_request}
          href={Paths.composition_change(@prefix, @key, @open_request.id)}
          class="ab-button"
        >
          Review Change Request
        </a>
        <button :if={@draft && @may_draft?} phx-click="discard" class="ab-danger">
          Discard Draft
        </button>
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

      <div :if={@proposing?} class="ab-card">
        <h2>Open a change request</h2>
        <p class="ab-desc" style="padding-left:0">
          The draft becomes a proposal. Somebody other than you approves it, and then
          it can be published as this composition's next version.
        </p>
        <form phx-submit="propose" class="ab-row">
          <input name="title" placeholder="What this change does" required style="width:26rem" />
          <button type="submit" class="ab-primary">Open</button>
          <button type="button" phx-click="toggle_propose">Cancel</button>
        </form>
      </div>

      <div :if={is_nil(@composition)} class="ab-card">
        <p class="ab-empty">No composition under <span class="ab-mono">{@key}</span>.</p>
      </div>

      <div :if={@composition && is_nil(@draft)} class="ab-card">
        <p :if={@version && @may_draft?} class="ab-empty">No draft is open.</p>
        <button :if={@version && @may_draft?} phx-click="open_draft" class="ab-primary">
          Open Draft
        </button>
        <p :if={@version && not @may_draft?} class="ab-empty">
          No draft is open, and you do not have permission to open one.
        </p>
        <p :if={is_nil(@version)} class="ab-empty">
          This composition has nothing published and no draft; there is nothing to edit.
        </p>
      </div>

      <div :if={@draft} class="ab-card ab-scroll">
        <h2>Nodes, in run order</h2>
        <p class="ab-desc" style="padding-left:0">
          Every change here is saved to the draft at once. Nothing runs in production
          until a change request is approved and published.
        </p>
        <View.nodes_table nodes={@draft_nodes} prefix={@prefix} editable={@may_draft?} />

        <div :if={@may_draft?} style="margin-top:.8rem">
          <button :if={not @adding?} phx-click="toggle_add">Add a node…</button>
          <form :if={@adding?} phx-submit="add_node" class="ab-row">
            <select name="agent_key" required>
              <option value="">choose an agent</option>
              <option :for={agent <- @agents} value={agent.key}>{agent.name || agent.key}</option>
            </select>
            <input name="label" placeholder="Node label (optional)" style="width:16rem" />
            <button type="submit" class="ab-primary">Add node</button>
            <button type="button" phx-click="toggle_add">Cancel</button>
          </form>
        </div>
      </div>

      <div :if={@draft && @draft_nodes != []} class="ab-card ab-scroll">
        <h2>Edges</h2>
        <p class="ab-desc" style="padding-left:0">
          Which node feeds which, and on what. An edge with a condition is a branch:
          the run takes it when the condition holds, and skips what it leads to when
          nothing does. A chain's edges are its order and are managed for you.
        </p>

        <View.edges_table edges={@draft_edges} editable={@may_draft?} />

        <div :if={@may_draft?} style="margin-top:.8rem">
          <button :if={not @connecting?} phx-click="toggle_edges">Connect two nodes…</button>
          <form :if={@connecting?} phx-submit="connect" class="ab-row">
            <select name="from" required>
              <option value="">from</option>
              <option :for={node <- @draft_nodes} value={node["id"]}>{node["label"]}</option>
            </select>
            <select name="to" required>
              <option value="">to</option>
              <option :for={node <- @draft_nodes} value={node["id"]}>{node["label"]}</option>
            </select>
            <select name="condition">
              <option value="">always</option>
              <option value="equals">when it equals</option>
              <option value="in">when it is one of</option>
              <option value="matches">when it matches</option>
              <option value="present">when it was written</option>
              <option value="otherwise">otherwise</option>
            </select>
            <input name="condition_key" placeholder="state key" style="width:9rem" />
            <input name="condition_value" placeholder="value" style="width:9rem" />
            <button type="submit" class="ab-primary">Connect</button>
            <button type="button" phx-click="toggle_edges">Cancel</button>
          </form>
        </div>
      </div>

      <View.node_modal
        :if={@editing && @draft}
        node={Enum.at(@draft_nodes, @editing - 1)}
        pattern={@draft.pattern}
        agents={@agents}
      />
    </.shell>
    """
  end
end

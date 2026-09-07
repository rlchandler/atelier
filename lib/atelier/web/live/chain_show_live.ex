defmodule Atelier.Web.ChainShowLive do
  @moduledoc """
  A chain end to end: which agents, in what order, at which versions — and
  the draft where that arrangement is changed.

  The version column is the part worth looking at. Each step is pinned, so this
  page answers "what is actually running" rather than "what would run if every
  step were current" — and it shows when a step's agent has moved on since the
  chain was published, which is the state most likely to surprise someone.

  Editing takes the path an agent takes. Open a draft; add, remove, reorder
  and reconfigure steps in it; run the suite against it; open a change
  request that somebody else approves. Nothing on this page publishes: step 3
  reading step 2's output is the entire structure of a chain, so a change to
  it is a change to production behaviour, and it is reviewed like one.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.ChangeRequests
  alias Atelier.Chains
  alias Atelier.Chains.Steps
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Schema.ChainVersion
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"chain_key" => key}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 2)
    actor = Atelier.Web.Router.actor_from_session(session)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       key: key,
       page_title: key,
       flash_note: nil,
       actor: actor,
       may_draft?: Actor.can?(actor, :draft),
       rt: nil,
       editing: nil,
       adding?: false,
       proposing?: false
     )
     |> load()
     |> Atelier.Web.Assistant.attach(Atelier.Assistant.Surfaces.Chain, actor)}
  end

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
      steps: annotate(version),
      draft_steps: annotate(draft),
      agents: Definitions.list_agents(),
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

  # Each step, plus whether its agent has moved on since the chain pinned it.
  # A pin that has fallen behind is not an error — it is the normal state after
  # someone publishes a step — but it is the thing you came here to find out.
  defp annotate(nil), do: []

  defp annotate(%ChainVersion{steps: steps}) do
    Enum.map(steps, fn step ->
      agent_key = step["agent_key"]
      pinned = step["agent_version"]
      live = live_version_number(agent_key)

      Map.merge(step, %{
        "live_version" => live,
        "behind?" => is_integer(pinned) and is_integer(live) and live > pinned,
        "missing?" => is_nil(live)
      })
    end)
  end

  defp live_version_number(agent_key) do
    case Definitions.get_agent_by_key(agent_key) do
      nil ->
        nil

      agent ->
        agent
        |> Definitions.versions()
        |> Enum.find(&(&1.id == agent.active_version_id))
        |> case do
          nil -> nil
          found -> found.version
        end
    end
  end

  # Against the draft when one is open, else the live version, through the
  # same dialog an agent's page opens. A chain test runs the runner production
  # runs.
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

  ## The draft ------------------------------------------------------------------

  def handle_event("open_draft", _params, socket) do
    case Chains.open_draft(socket.assigns.chain, socket.assigns.actor) do
      {:ok, _draft} ->
        {:noreply, socket |> load() |> assign(flash_note: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not open a draft: #{explain(reason)}")}
    end
  end

  def handle_event("discard", _params, socket) do
    case Chains.discard_draft(socket.assigns.chain, socket.assigns.actor) do
      {:ok, _chain} ->
        {:noreply,
         socket |> load() |> assign(flash_note: "Draft discarded.", editing: nil, adding?: false)}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not discard: #{explain(reason)}")}
    end
  end

  def handle_event("toggle_add", _params, socket),
    do: {:noreply, assign(socket, adding?: not socket.assigns.adding?, flash_note: nil)}

  def handle_event("add_step", %{"agent_key" => agent_key} = params, socket) do
    if Enum.any?(socket.assigns.agents, &(&1.key == agent_key)) do
      save(socket, &Steps.add(&1, agent_key, params["name"]), "Added #{agent_key} to the draft.")
      |> then(fn {:noreply, socket} -> {:noreply, assign(socket, adding?: false)} end)
    else
      {:noreply, assign(socket, flash_note: "Pick an agent the builder knows about.")}
    end
  end

  def handle_event("remove_step", %{"position" => position}, socket) do
    save(socket, &Steps.remove(&1, index(position)), "Removed the step from the draft.")
  end

  def handle_event("move", %{"position" => position, "direction" => direction}, socket) do
    save(
      socket,
      &Steps.move(&1, index(position), if(direction == "up", do: :up, else: :down)),
      nil
    )
  end

  def handle_event("edit_step", %{"position" => position}, socket),
    do: {:noreply, assign(socket, editing: index(position), flash_note: nil)}

  def handle_event("close_modal", _params, socket), do: {:noreply, assign(socket, editing: nil)}

  def handle_event("save_step", %{"position" => position} = params, socket) do
    save(socket, &Steps.put_settings(&1, index(position), params), "Step saved to the draft.")
    |> then(fn {:noreply, socket} -> {:noreply, assign(socket, editing: nil)} end)
  end

  def handle_event("toggle_propose", _params, socket),
    do: {:noreply, assign(socket, proposing?: not socket.assigns.proposing?, flash_note: nil)}

  def handle_event("propose", %{"title" => title}, socket) do
    chain = Chains.get(socket.assigns.key)

    case ChangeRequests.open(chain, socket.assigns.actor, %{title: title}) do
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
  # request's evidence, so a reviewer sees what was verified rather than
  # having to take it on trust.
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

  # Every edit is the same shape: take the draft's steps, change them, save.
  # No draft open means opening one first — a reorder on the live table is
  # the way most edits start.
  defp save(socket, change, note) do
    with {:ok, draft} <- Chains.open_draft(socket.assigns.chain, socket.assigns.actor),
         {:ok, _draft} <- Chains.save_draft(draft, change.(draft.steps), socket.assigns.actor) do
      {:noreply, socket |> load() |> assign(flash_note: note)}
    else
      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Could not change the draft: #{explain(reason)}")}
    end
  end

  defp index(value) when is_integer(value), do: value
  defp index(value) when is_binary(value), do: String.to_integer(value)

  defp explain(:forbidden), do: "you do not have permission to draft"
  defp explain(:no_active_version), do: "this chain has nothing published to draft from"
  defp explain(:no_draft), do: "there is no draft to propose"
  defp explain(%Ecto.Changeset{} = changeset), do: changeset_text(changeset)
  defp explain({:not_a_draft, status}), do: "that version is #{status}, not a draft"
  defp explain(other), do: inspect(other)

  defp changeset_text(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field}: #{Enum.join(messages, ", ")}" end)
  end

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
        <span :if={@draft} class="ab-pill warn">draft open</span>
        <span :if={@chain && is_nil(@version)} class="ab-pill mute">never published</span>
      </:title_meta>

      <:actions>
        <button :if={@version || @draft} phx-click="open_run_tests">Run Tests</button>
        <button :if={@chain && is_nil(@draft) && @version && @may_draft?} phx-click="open_draft" class="ab-primary">
          Open Draft
        </button>
        <button :if={@draft && @may_draft? && is_nil(@open_request)} phx-click="toggle_propose" class="ab-primary">
          Open Change Request
        </button>
        <a :if={@open_request} href={Paths.chain_change(@prefix, @key, @open_request.id)} class="ab-button">
          Review Change Request
        </a>
        <button :if={@draft && @may_draft?} phx-click="discard" class="ab-danger">Discard Draft</button>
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

      <div :if={@proposing?} class="ab-card">
        <h2>Open a change request</h2>
        <p class="ab-desc" style="padding-left:0">
          The draft becomes a proposal. Somebody other than you approves it, and
          then it can be published as the chain's next version.
        </p>
        <form phx-submit="propose" class="ab-row">
          <input name="title" placeholder="What this change does" required style="width:26rem" />
          <button type="submit" class="ab-primary">Open</button>
          <button type="button" phx-click="toggle_propose">Cancel</button>
        </form>
      </div>

      <div :if={is_nil(@chain)} class="ab-card">
        <p class="ab-empty">No chain under <span class="ab-mono">{@key}</span>.</p>
      </div>

      <div :if={@chain && is_nil(@version) && is_nil(@draft)} class="ab-card">
        <p class="ab-empty">
          This chain has no versions at all. Its draft was discarded before it was
          ever published; there is nothing to run and nothing to draft from.
        </p>
      </div>

      <%!-- The draft, when one is open: the table that is edited. --%>
      <div :if={@draft} class="ab-card ab-scroll">
        <h2>Draft — steps, in run order</h2>
        <p class="ab-desc" style="padding-left:0">
          Draft v{@draft.version}. Every change here is saved to the draft at once;
          nothing runs in production until the change request is published.
        </p>
        <.steps_table steps={@draft_steps} prefix={@prefix} editable={@may_draft?} />

        <div :if={@may_draft?} style="margin-top:.8rem">
          <button :if={not @adding?} phx-click="toggle_add">Add a step…</button>
          <form :if={@adding?} phx-submit="add_step" class="ab-row">
            <select name="agent_key" required>
              <option value="">choose an agent</option>
              <option :for={agent <- @agents} value={agent.key}>{agent.name || agent.key}</option>
            </select>
            <input name="name" placeholder="Step name (optional)" style="width:16rem" />
            <button type="submit" class="ab-primary">Add step</button>
            <button type="button" phx-click="toggle_add">Cancel</button>
          </form>
        </div>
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
        </dl>
        <p class="ab-empty">
          Each step is pinned to an agent version. Publishing a step's agent does not
          change this chain; republishing the chain does.
        </p>
      </div>

      <div :if={@steps != []} class="ab-card ab-scroll">
        <h2>{if @draft, do: "Live steps, in run order", else: "Steps, in run order"}</h2>
        <.steps_table steps={@steps} prefix={@prefix} editable={false} />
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

      <.step_modal :if={@editing && @draft} step={Steps.at(@draft_steps, @editing)} steps={@draft_steps} agents={@agents} />
    </.shell>
    """
  end

  attr(:steps, :list, required: true)
  attr(:prefix, :string, required: true)
  attr(:editable, :boolean, default: false)

  defp steps_table(assigns) do
    ~H"""
    <table>
      <thead>
        <tr>
          <th>#</th>
          <th>Step</th>
          <th>Agent</th>
          <th>Pinned</th>
          <th>Runs as</th>
          <th :if={@editable}>Edit</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={step <- @steps}>
          <td class="ab-mono">{step["position"]}</td>
          <td>{step["name"]}</td>
          <td>
            <a href={Paths.agent(@prefix, step["agent_key"])} class="ab-mono">
              {step["agent_key"]}
            </a>
          </td>
          <td class="ab-mono">
            <span :if={step["agent_version"]}>v{step["agent_version"]}</span>
            <span :if={is_nil(step["agent_version"])} class="ab-pill warn">follows live</span>
            <span :if={step["behind?"]} class="ab-pill warn">
              agent is on v{step["live_version"]}
            </span>
            <span :if={step["missing?"]} class="ab-pill err">agent not adopted</span>
          </td>
          <td>
            <span class="ab-pill mute">{step["handoff"] || "accumulate"}</span>
            <span :if={step["gate"]} class="ab-pill warn">gate: {step["gate"]}</span>
            <span :if={step["verify"]} class="ab-pill mute">verify: {step["verify"]}</span>
            <span :if={step["repair"]} class="ab-pill mute">
              repair ×{step["repair"]["max"] || 1}{if step["repair"]["step"], do: " via #{step["repair"]["step"]}"}
            </span>
            <span :if={step["context"] && step["context"] != []} class="ab-mono ab-desc">
              needs {Enum.join(step["context"], ", ")}
            </span>
          </td>
          <td :if={@editable}>
            <span class="ab-row ab-holder">
              <button phx-click="move" phx-value-position={step["position"]} phx-value-direction="up" title="Move up">
                ↑
              </button>
              <button phx-click="move" phx-value-position={step["position"]} phx-value-direction="down" title="Move down">
                ↓
              </button>
              <button phx-click="edit_step" phx-value-position={step["position"]}>Settings…</button>
              <button phx-click="remove_step" phx-value-position={step["position"]} class="ab-danger">
                Remove
              </button>
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr(:step, :map, required: true)
  attr(:steps, :list, required: true)
  attr(:agents, :list, required: true)

  defp step_modal(assigns) do
    agent = Enum.find(assigns.agents, &(&1.key == assigns.step["agent_key"]))

    pins =
      case agent do
        nil ->
          []

        agent ->
          agent
          |> Definitions.versions()
          |> Enum.filter(&(&1.status == "published"))
          |> Enum.map(fn version ->
            {version.version, version.id == agent.active_version_id}
          end)
      end

    repair = assigns.step["repair"] || %{}

    assigns =
      assign(assigns,
        pins: pins,
        repair: repair,
        others: Enum.reject(assigns.steps, &(&1["position"] == assigns.step["position"]))
      )

    ~H"""
    <.modal title={"Step #{@step["position"]} · #{@step["name"]}"} on_close="close_modal">
      <form phx-submit="save_step" id={"step-form-#{@step["position"]}"}>
        <input type="hidden" name="position" value={@step["position"]} />

        <label class="ab-field">
          <span>Name</span>
          <input name="name" value={@step["name"]} />
        </label>

        <label class="ab-field">
          <span>Agent version</span>
          <select name="pin">
            <option value="live" selected={is_nil(@step["agent_version"])}>follow the agent's live version</option>
            <option :for={{number, live?} <- @pins} value={number} selected={@step["agent_version"] == number}>
              v{number}{if live?, do: " (live)"}
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Hand-off</span>
          <select name="handoff">
            <option value="" selected={is_nil(@step["handoff"])}>accumulate (default)</option>
            <option :for={handoff <- ChainVersion.handoffs()} value={handoff} selected={@step["handoff"] == handoff}>
              {handoff}
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Gate</span>
          <select name="gate">
            <option value="" selected={is_nil(@step["gate"])}>none</option>
            <option :for={gate <- ChainVersion.gates()} value={gate} selected={@step["gate"] == gate}>
              {gate} — pause for a person before this step runs
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Verify</span>
          <input name="verify" value={@step["verify"]} placeholder="a check the host runs on this step's answer" />
        </label>

        <div class="ab-row">
          <label class="ab-field">
            <span>Repair, at most</span>
            <input name="repair_max" type="number" min="0" value={@repair["max"]} placeholder="times" />
          </label>
          <label class="ab-field">
            <span>Repair via step</span>
            <select name="repair_step">
              <option value="" selected={is_nil(@repair["step"])}>this step</option>
              <option :for={other <- @others} value={other["name"]} selected={@repair["step"] == other["name"]}>
                {other["name"]}
              </option>
            </select>
          </label>
        </div>

        <label class="ab-field">
          <span>Context variables</span>
          <input name="context" value={Enum.join(@step["context"] || [], ", ")} placeholder="names the host supplies, comma-separated" />
        </label>
      </form>

      <:footer>
        <button type="button" phx-click="close_modal">Cancel</button>
        <button type="submit" form={"step-form-#{@step["position"]}"} class="ab-primary">Save to draft</button>
      </:footer>
    </.modal>
    """
  end
end

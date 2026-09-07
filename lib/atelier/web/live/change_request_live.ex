defmodule Atelier.Web.ChangeRequestLive do
  @moduledoc """
  The review surface: what changes, what it would reach, and whether it passed.

  A reviewer should be able to answer "should this ship" without leaving the
  page, which means three things have to be here rather than a click away — the
  structural diff of what actually changes, the blast radius of what else it
  touches, and the suite result standing as evidence.

  It also shows what is *stopping* a publish as a list rather than a disabled
  button. A button that does nothing teaches people to click it twice; a list of
  reasons tells them what to do.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actors
  alias Atelier.ChangeRequests
  alias Atelier.Chains
  alias Atelier.Definitions
  alias Atelier.Publish
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Paths
  alias Atelier.Web.Router, as: BuilderRouter

  # The same screen reviews an agent's request and a chain's: which it is comes
  # from the route, and only the "what changes" card reads differently.
  @impl true
  def mount(params, session, socket) do
    {kind, key} =
      case params do
        %{"chain_key" => key} -> {:chain, key}
        %{"agent_key" => key} -> {:agent, key}
      end

    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(kind, params))

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       kind: kind,
       key: key,
       actor: BuilderRouter.actor_from_session(session),
       flash_note: nil,
       break_glass_open: false,
       page_title: "Change Requests · #{key}"
     )
     |> load(params)
     |> Atelier.Web.Assistant.attach(
       Atelier.Assistant.Surfaces.ChangeRequest,
       BuilderRouter.actor_from_session(session)
     )}
  end

  # /:agent_key/changes is two deep and /chains/:key/changes three; an `:id`
  # adds one more.
  defp depth(kind, params) do
    base = if kind == :chain, do: 3, else: 2
    if Map.has_key?(params, "id"), do: base + 1, else: base
  end

  defp load(%{assigns: %{kind: :chain}} = socket, params) do
    chain = Chains.get(socket.assigns.key)
    subject = chain && Subject.chain(chain)
    requests = (subject && ChangeRequests.list_for(subject)) || []

    socket
    |> assign(agent: nil, chain: chain, subject: subject, requests: requests)
    |> assign(selected: selected_request(requests, params))
    |> assign_review()
  end

  defp load(socket, params) do
    agent = Definitions.get_agent_by_key(socket.assigns.key)
    subject = agent && Subject.agent(agent)
    requests = (agent && ChangeRequests.list(agent.id)) || []

    socket
    |> assign(agent: agent, chain: nil, subject: subject, requests: requests)
    |> assign(selected: selected_request(requests, params))
    |> assign_review()
  end

  defp selected_request(requests, %{"id" => id}), do: Enum.find(requests, &(&1.id == id))
  defp selected_request([first | _], _params), do: first
  defp selected_request([], _params), do: nil

  defp assign_review(%{assigns: %{selected: nil}} = socket) do
    assign(socket, diff: nil, blockers: [], events: [], radius: nil, required_cases: [])
  end

  defp assign_review(%{assigns: %{selected: cr, actor: actor, subject: subject}} = socket) do
    assign(socket,
      diff: ChangeRequests.review_diff(cr),
      blockers: ChangeRequests.blockers(cr, actor),
      events: ChangeRequests.events(cr),
      radius: ChangeRequests.blast_radius(cr),
      required_cases: Tests.blocking(subject),
      stale_approvals: ChangeRequests.stale_approvals(cr)
    )
  end

  @impl true
  def handle_event("select", %{"id" => id}, socket) do
    {:noreply, socket |> load(%{"id" => id}) |> assign(flash_note: nil)}
  end

  def handle_event("approve", %{"id" => id}, socket) do
    request = Enum.find(socket.assigns.requests, &(&1.id == id))

    case ChangeRequests.approve(request, socket.assigns.actor) do
      {:ok, _} -> {:noreply, socket |> load(%{"id" => id}) |> assign(flash_note: "Approved.")}
      {:error, reason} -> {:noreply, assign(socket, flash_note: explain(reason))}
    end
  end

  def handle_event("publish", %{"id" => id}, socket) do
    request = Enum.find(socket.assigns.requests, &(&1.id == id))

    case Publish.publish(request, socket.assigns.actor) do
      {:ok, _} ->
        {:noreply, socket |> load(%{"id" => id}) |> assign(flash_note: "Published.")}

      {:error, {:blocked, blockers}} ->
        {:noreply,
         assign(socket, flash_note: "Blocked: #{Enum.map_join(blockers, ", ", &explain/1)}")}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: explain(reason))}
    end
  end

  def handle_event("toggle_break_glass", _params, socket) do
    {:noreply, assign(socket, break_glass_open: not socket.assigns.break_glass_open)}
  end

  def handle_event("break_glass", %{"reason" => reason}, socket) do
    # The request under review is already in assigns; a hidden `name="id"` field
    # would shadow the form element's own DOM id, which LiveView rightly warns
    # about.
    request = socket.assigns.selected
    id = request.id

    case Publish.break_glass(request, socket.assigns.actor, reason) do
      {:ok, _} ->
        {:noreply,
         socket
         |> load(%{"id" => id})
         |> assign(
           break_glass_open: false,
           flash_note: "Published without approval. This is on the record."
         )}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: explain(reason))}
    end
  end

  def handle_event("ai_" <> _ = event, params, socket),
    do: Atelier.Web.Assistant.handle_event(event, params, socket)

  defp explain(:not_approved), do: "nobody has approved it yet"
  defp explain(:author_cannot_approve), do: "you opened this — somebody else has to approve it"
  defp explain(:not_a_person), do: "sign in to approve; a shared secret is not a person"
  defp explain(:no_publish_permission), do: "you do not have permission to publish"
  defp explain(:forbidden), do: "you do not have permission to do that"
  defp explain(:stale), do: "the live version moved since this was opened — rebase it"
  defp explain(:required_tests_failing), do: "a required test is failing for this candidate"
  defp explain(:reason_required), do: "a break-glass publish needs a written reason"
  defp explain({:wrong_status, status}), do: "this request is #{status}"

  # Names the variables rather than the count: the fix is either to give the
  # call site that value or to stop asking for it, and both start with knowing
  # which one it is.
  defp explain({:unsatisfiable_context, names}) do
    "nothing supplies #{Enum.join(names, ", ")} where this agent runs — " <>
      "it would render blank on every request"
  end

  defp explain({:unimplemented_tools, names}) do
    "#{Enum.join(names, ", ")} #{if length(names) == 1, do: "has", else: "have"} " <>
      "no implementation here — the model would be offered a tool that cannot run"
  end

  defp explain({:unfulfilled_tools, names}) do
    "#{Enum.join(names, ", ")} #{if length(names) == 1, do: "is", else: "are"} implemented " <>
      "here, but not as the contract describes — the model would be told one thing " <>
      "and the code would do another"
  end

  defp explain({:unimplemented_middleware, names}) do
    "#{Enum.join(names, ", ")} #{if length(names) == 1, do: "is", else: "are"} named here " <>
      "and nothing implements #{if length(names) == 1, do: "it", else: "them"}"
  end

  defp explain({:missing_locked_middleware, names}) do
    "#{Enum.join(names, ", ")} cannot be left out — a published agent without " <>
      "#{if length(names) == 1, do: "it", else: "them"} is one nothing can account for afterwards"
  end

  defp explain({:unknown_verifications, names}) do
    "#{Enum.join(names, ", ")} — no such verification; the step would fail as soon as it finished"
  end

  defp explain({:unresolvable_steps, names}) do
    "#{Enum.join(names, ", ")} #{if length(names) == 1, do: "names", else: "name"} an agent " <>
      "version nothing can resolve — the chain would stop there"
  end

  defp explain(other), do: inspect(other)

  @impl true
  def handle_info({:atelier_assistant, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  def handle_info({:atelier_assistant, :apply, _, _, _} = message, socket),
    do: Atelier.Web.Assistant.handle_info(message, socket)

  @doc false
  def assistant_reload(socket) do
    load(socket, %{"id" => socket.assigns.selected && socket.assigns.selected.id})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      ai={assigns[:ai]}
      title="Change Requests"
      prefix={@prefix}
      agent_key={if @kind == :agent, do: @key}
      subject={if @kind == :chain, do: {:chain, @key}}
      active={:changes}
    >
      <:breadcrumb>
        <a :if={@kind == :agent} href={Paths.index(@prefix)}>Agents</a>
        <a :if={@kind == :chain} href={Paths.chains(@prefix)}>Chains</a> /
        <a :if={@kind == :agent} href={Paths.agent(@prefix, @key)}>{agent_display_name(@key)}</a>
        <a :if={@kind == :chain} href={Paths.chain(@prefix, @key)}>{(@chain && (@chain.name || @chain.key)) || @key}</a>
        / Change Requests
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@requests == []} class="ab-card">
        <p class="ab-empty">
          No change requests. Editing a draft and opening one is the only way
          {if @kind == :chain, do: "a chain", else: "an agent"} reaches production —
          there is deliberately no direct publish.
        </p>
      </div>

      <div :if={@requests != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Title</th>
              <th>Status</th>
              <th>Author</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={request <- @requests}>
              <td><span class="ab-clamp" title={request.title}>{request.title}</span></td>
              <td>
                <span class={"ab-pill #{status_class(request.status)}"}>{request.status}</span>
                <span :if={request.break_glass} class="ab-pill err">break-glass</span>
              </td>
              <td class="ab-mono">
                <span class="ab-truncate" title={Actors.label(request.author_id)}>
                  {Actors.label(request.author_id)}
                </span>
              </td>
              <td>
                <button phx-click="select" phx-value-id={request.id}>
                  {if @selected && @selected.id == request.id, do: "Selected", else: "Review"}
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@selected}>
        <div class="ab-card">
          <h2>What changes</h2>
          <p :if={is_nil(@diff)} class="ab-empty">The candidate could not be read.</p>
          <p :if={@diff && @diff["identical"]} class="ab-empty">
            Nothing changes. This request would publish the definition already live.
          </p>
          <ul :if={@diff && !@diff["identical"]} class="ab-mono">
            <li :for={label <- @diff["changed"]}>{label}</li>
          </ul>
          <pre :if={@diff && @diff["system_prompt"]}>{@diff["system_prompt"]["to"]}</pre>

          <%!-- A chain's candidate, as it would run: the whole arrangement,
                since a reviewer approves an order and a set of hand-offs. --%>
          <div :if={@kind == :chain && @diff && @diff["to"] != []} class="ab-scroll" style="margin-top:.8rem">
            <table>
              <thead>
                <tr>
                  <th>#</th>
                  <th>Step</th>
                  <th>Agent</th>
                  <th>Pinned</th>
                  <th>Runs as</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={step <- @diff["to"]}>
                  <td class="ab-mono">{step["position"]}</td>
                  <td>{step["name"]}</td>
                  <td class="ab-mono">{step["agent_key"]}</td>
                  <td class="ab-mono">{if step["agent_version"], do: "v#{step["agent_version"]}", else: "follows live"}</td>
                  <td>
                    <span class="ab-pill mute">{step["handoff"] || "accumulate"}</span>
                    <span :if={step["gate"]} class="ab-pill warn">gate: {step["gate"]}</span>
                    <span :if={step["verify"]} class="ab-pill mute">verify: {step["verify"]}</span>
                    <span :if={step["repair"]} class="ab-pill mute">repair ×{step["repair"]["max"] || 1}</span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div :if={@radius && @kind == :agent} class="ab-card">
          <h2>What it reaches</h2>
          <p :if={@radius.chains == [] and @radius.tools == []} class="ab-empty">
            Nothing else uses this agent.
          </p>
          <p :if={@radius.chains != []}>
            Chains: <span class="ab-mono">{Enum.join(@radius.chains, ", ")}</span>
            — publishing this changes those pipelines the next time they are republished.
          </p>
          <p :if={@radius.tools != []}>
            Tools: <span class="ab-mono">{Enum.join(@radius.tools, ", ")}</span>
          </p>
        </div>

        <div class="ab-card">
          <h2>Evidence</h2>
          <p :if={@required_cases == []} class="ab-empty">
            This {if @kind == :chain, do: "chain", else: "agent"} has no required test cases.
            Nothing is blocking on tests — which is worth knowing before approving, not after.
          </p>
          <ul :if={@required_cases != []}>
            <li :for={test_case <- @required_cases} class="ab-mono">{test_case.name}</li>
          </ul>
        </div>

        <div class="ab-card">
          <h2>Ship it</h2>

          <p :if={@stale_approvals != []} class="ab-pill warn">
            {length(@stale_approvals)} approval(s) no longer apply — the candidate changed after them.
          </p>

          <p :if={@blockers == []}>
            Nothing is blocking this.
          </p>
          <ul :if={@blockers != []}>
            <li :for={blocker <- @blockers}>{explain(blocker)}</li>
          </ul>

          <div class="ab-row">
            <button phx-click="approve" phx-value-id={@selected.id} class="ab-primary">
              Approve
            </button>
            <button phx-click="publish" phx-value-id={@selected.id}>Publish</button>
            <button phx-click="toggle_break_glass" class="ab-danger">Break Glass</button>
          </div>

          <form :if={@break_glass_open} phx-submit="break_glass" style="margin-top:.9rem">
            <p>
              Publishes without approval. Permanently recorded on this request and
              logged. For an incident, not for a hurry.
            </p>
            <span class="ab-row">
              <input name="reason" placeholder="Why this cannot wait" required style="width:26rem" />
              <button type="submit" class="ab-danger">Publish Without Approval</button>
            </span>
          </form>
        </div>

        <div class="ab-card">
          <h2>Trail</h2>
          <ul>
            <li :for={event <- @events}>
              <span class="ab-mono">{event.type}</span>
              by <span class="ab-mono">{Actors.label(event.actor_id)}</span>
              <span :if={event.body}>— {event.body}</span>
            </li>
          </ul>
        </div>
      </div>
    </.shell>
    """
  end

  defp status_class("published"), do: "ok"
  defp status_class("approved"), do: "ok"
  defp status_class("rejected"), do: "err"
  defp status_class("withdrawn"), do: "mute"
  defp status_class(_), do: "warn"
end

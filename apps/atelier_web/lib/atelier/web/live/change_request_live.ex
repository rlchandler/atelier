defmodule Atelier.Web.ChangeRequestLive do
  @moduledoc """
  The review surface: what changes, what it would reach, and whether it passed.

  A reviewer should be able to answer "should this ship" without leaving the
  page, which means three things have to be here rather than a click away — the
  structural diff of what actually changes, the blast radius of what else it
  touches, and the suite result standing as evidence.

  Every section of the diff is shown, not only named: a list that says
  "context_variables" and nothing else tells a reviewer that something moved
  and leaves them to go and find out what.

  It also shows what is *stopping* a publish as a list rather than a disabled
  button. A button that does nothing teaches people to click it twice; a list of
  reasons tells them what to do.

  The buttons are contextual for the same reason: Approve is there for
  someone who may approve this request and has not, Publish once nothing
  blocks it, Break Glass only while an approval is what is missing, and
  nothing at all once the request is published or withdrawn.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Actor
  alias Atelier.Actors
  alias Atelier.ChangeRequests
  alias Atelier.Compositions
  alias Atelier.Definitions
  alias Atelier.Publish
  alias Atelier.Schema.ChangeRequest
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.TextDiff
  alias Atelier.Web.Paths
  alias Atelier.Web.Router, as: BuilderRouter

  # The same screen reviews an agent's request and a composition's: which it is comes
  # from the route, and only the "what changes" card reads differently.
  @impl true
  def mount(params, session, socket) do
    {kind, key} =
      case params do
        %{"composition_key" => key} -> {:composition, key}
        %{"agent_key" => key} -> {:agent, key}
      end

    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(kind, params))

    # The session's path is the one the *live session* was first loaded on, and
    # a `push_navigate` within it never updates that — so a screen reached by
    # one would compute its prefix from another screen's depth and drop a
    # segment from every link. Recomputed from the live URL on every
    # navigation, which includes the one that follows mount.
    socket =
      attach_hook(socket, :atelier_prefix, :handle_params, fn params, uri, socket ->
        {:cont, assign(socket, prefix: Paths.prefix_from_uri(uri, depth(kind, params)))}
      end)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       kind: kind,
       key: key,
       actor: BuilderRouter.actor_from_session(session),
       flash_note: nil,
       break_glass_open: false,
       request_changes_open: false,
       page_title: "Change Requests · #{key}"
     )
     |> load(params)
     |> Atelier.Web.Assistant.attach(
       Atelier.Assistant.Surfaces.ChangeRequest,
       BuilderRouter.actor_from_session(session)
     )}
  end

  # /:agent_key/changes is two deep and /compositions/:key/changes three; an `:id`
  # adds one more.
  defp depth(kind, params) do
    base = if kind == :composition, do: 3, else: 2
    if Map.has_key?(params, "id"), do: base + 1, else: base
  end

  defp load(%{assigns: %{kind: :composition}} = socket, params) do
    composition = Compositions.get(socket.assigns.key)
    subject = composition && Subject.composition(composition)
    requests = (subject && ChangeRequests.list_for(subject)) || []

    socket
    |> assign(agent: nil, composition: composition, subject: subject, requests: requests)
    |> assign(selected: selected_request(requests, params))
    |> assign_review()
  end

  defp load(socket, params) do
    agent = Definitions.get_agent_by_key(socket.assigns.key)
    subject = agent && Subject.agent(agent)
    requests = (agent && ChangeRequests.list(agent.id)) || []

    socket
    |> assign(agent: agent, composition: nil, subject: subject, requests: requests)
    |> assign(selected: selected_request(requests, params))
    |> assign_review()
  end

  defp selected_request(requests, %{"id" => id}), do: Enum.find(requests, &(&1.id == id))
  defp selected_request([first | _], _params), do: first
  defp selected_request([], _params), do: nil

  defp assign_review(%{assigns: %{selected: nil}} = socket) do
    assign(socket,
      diff: nil,
      blockers: [],
      events: [],
      radius: nil,
      required_cases: [],
      actions: %{}
    )
  end

  defp assign_review(%{assigns: %{selected: cr, actor: actor, subject: subject}} = socket) do
    blockers = ChangeRequests.blockers(cr, actor)
    diff = ChangeRequests.review_diff(cr)

    assign(socket,
      diff: diff,
      prompt_diff: prompt_diff(diff),
      blockers: blockers,
      events: ChangeRequests.events(cr),
      radius: ChangeRequests.blast_radius(cr),
      required_cases: Tests.blocking(subject),
      stale_approvals: ChangeRequests.stale_approvals(cr),
      actions: actions(cr, actor, blockers)
    )
  end

  # The prompt as a line diff, which is what a reviewer reads; the whole
  # prompt is there behind a disclosure for when the lines need their
  # surroundings.
  defp prompt_diff(%{"system_prompt" => %{"to" => to} = change}) when is_binary(to) do
    ops = TextDiff.lines(change["from"] || "", to)
    %{ops: TextDiff.hunks(ops), summary: TextDiff.summary(ops)}
  end

  defp prompt_diff(_diff), do: nil

  # Which buttons make sense for this person, on this request, right now.
  # The library still enforces every rule on the click; this only decides
  # what is worth offering.
  defp actions(cr, actor, blockers) do
    live? = cr.status in ["open", "approved"]
    author? = actor.id == cr.author_id
    may_approve? = Actor.identified?(actor) and Actor.can?(actor, :approve)
    may_publish? = Actor.can?(actor, :publish)
    approved_by_me? = Enum.any?(ChangeRequests.approvals(cr), &(&1.actor_id == actor.id))

    %{
      # Mirrors `ChangeRequests.approve/3`, including the development switch
      # that lets one person drive a change end to end.
      approve?:
        live? and may_approve? and not approved_by_me? and
          (not author? or Application.get_env(:atelier, :allow_self_approval, false)),
      approved_by_me?: live? and approved_by_me?,
      publish?: live? and may_publish? and blockers == [],
      # Break glass exists for an approval that cannot be had, not for a
      # failing test or a stale base — those have their own fixes.
      break_glass?: live? and may_publish? and :not_approved in blockers,
      request_changes?: live? and may_approve? and not author?,
      withdraw?: live? and (author? or may_approve?),
      # Why there is no Approve, for the person looking for it.
      approve_note:
        cond do
          not live? ->
            nil

          approved_by_me? ->
            nil

          author? and not Application.get_env(:atelier, :allow_self_approval, false) ->
            "You opened this — somebody else has to approve it."

          not Actor.identified?(actor) ->
            "Sign in to approve; a shared secret is not a person."

          not Actor.can?(actor, :approve) ->
            "Approving takes someone on the approver list."

          true ->
            nil
        end
    }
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

  def handle_event("withdraw", %{"id" => id}, socket) do
    request = Enum.find(socket.assigns.requests, &(&1.id == id))

    case ChangeRequests.withdraw(request, socket.assigns.actor) do
      {:ok, _} -> {:noreply, socket |> load(%{"id" => id}) |> assign(flash_note: "Withdrawn.")}
      {:error, reason} -> {:noreply, assign(socket, flash_note: explain(reason))}
    end
  end

  def handle_event("request_changes", %{"comment" => comment}, socket) do
    request = socket.assigns.selected

    case ChangeRequests.request_changes(request, socket.assigns.actor, comment) do
      {:ok, _} ->
        {:noreply,
         socket
         |> load(%{"id" => request.id})
         |> assign(flash_note: "Sent back to the author. It reopens when they propose again.")}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: explain(reason))}
    end
  end

  def handle_event("toggle_break_glass", _params, socket) do
    {:noreply, assign(socket, break_glass_open: not socket.assigns.break_glass_open)}
  end

  def handle_event("toggle_request_changes", _params, socket) do
    {:noreply, assign(socket, request_changes_open: not socket.assigns.request_changes_open)}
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

  defp explain({:undeclared_middleware_variables, names}) do
    "middleware options refer to #{Enum.join(names, ", ")}, which the definition does not " <>
      "declare as context variables — declare them, or write the values in"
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

  defp explain({:unknown_verifications, names}) do
    "#{Enum.join(names, ", ")} — no such verification; the node would fail as soon as it finished"
  end

  defp explain({:unresolvable_nodes, names}) do
    "#{Enum.join(names, ", ")} #{if length(names) == 1, do: "names", else: "name"} an agent " <>
      "version nothing can resolve — the composition would stop there"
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
      subject={if @kind == :composition, do: {:composition, @key}}
      active={:changes}
    >
      <:breadcrumb>
        <a :if={@kind == :agent} href={Paths.index(@prefix)}>Agents</a>
        <a :if={@kind == :composition} href={Paths.compositions(@prefix)}>Compositions</a> /
        <a :if={@kind == :agent} href={Paths.agent(@prefix, @key)}>{agent_display_name(@key)}</a>
        <a :if={@kind == :composition} href={Paths.composition(@prefix, @key)}>{(@composition && (@composition.name || @composition.key)) || @key}</a>
        / Change Requests
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@requests == []} class="ab-card">
        <p class="ab-empty">
          No change requests. Editing a draft and opening one is the only way
          {if @kind == :composition, do: "a composition", else: "an agent"} reaches production —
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
              <%!-- The status as it stands: an approved request whose
                    candidate has since moved is not approved any more, and a
                    chip that says otherwise is a chip about something that
                    cannot publish. --%>
              <td>
                <span class={"ab-pill #{status_class(ChangeRequests.status(request))}"}>
                  {ChangeRequests.status(request)}
                </span>
                <span :if={request.break_glass} class="ab-pill err">break-glass</span>
              </td>
              <td class="ab-mono">
                <span class="ab-truncate" title={Actors.label(request.author_id)}>
                  {Actors.label(request.author_id)}
                </span>
              </td>
              <td>
                <button phx-click="select" phx-value-id={request.id}>
                  {cond do
                    @selected && @selected.id == request.id -> "Selected"
                    ChangeRequest.open?(request) -> "Review"
                    true -> "View"
                  end}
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

          <%!-- The model, key by key: a temperature that moved is a change
                somebody has to see, not a word in a summary list. --%>
          <div :if={is_list(@diff["model"])} class="ab-var">
            <span class="ab-facet-label">Model</span>
            <ul class="ab-items">
              <li :for={change <- @diff["model"]} class="ab-mono">
                {change["key"]}: {show(change["from"])} &rarr; {show(change["to"])}
              </li>
            </ul>
          </div>

          <.list_change :for={key <- ~w(tools middleware fallback_models subagents)} label={label_for(key)} change={@diff[key]} />

          <%!-- A context variable in full: a prompt that reads {{workdir}} is
                broken by a variable nothing supplies, so what one *is* matters
                more than that its name appeared. --%>
          <div :if={@diff["context_variables"]} class="ab-var">
            <span class="ab-facet-label">Context variables</span>
            <ul class="ab-items">
              <li :for={variable <- @diff["context_variables"]["variables"] || []}>
                <span class="ab-item-head">
                  <span class={"ab-pill #{variable_class(variable["change"])}"}>{variable["change"]}</span>
                  <span class="ab-mono"><strong>&#123;&#123;{variable["name"]}&#125;&#125;</strong></span>
                  <span :if={variable["to"]} class="ab-pill mute">{variable["to"]["type"]}</span>
                  <span :if={variable["to"] && variable["to"]["required"]} class="ab-pill warn">required</span>
                </span>
                <span :if={variable["to"] && variable["to"]["description"]} class="ab-desc">
                  {variable["to"]["description"]}
                </span>
                <span :if={variable["to"] && variable["to"]["source"]} class="ab-desc ab-mono">
                  filled from {variable["to"]["source"]}
                </span>
                <span :if={variable["change"] == "removed" && variable["from"]} class="ab-desc">
                  was: {variable["from"]["description"]}
                </span>
                <span :if={variable["change"] == "changed" && variable["from"]} class="ab-desc ab-mono">
                  was {variable["from"]["type"]}{if variable["from"]["required"], do: ", required"}
                  &mdash; {variable["from"]["description"]}
                </span>
              </li>
            </ul>
          </div>

          <div :if={@diff["output_schema"]} class="ab-var">
            <span class="ab-facet-label">Output schema</span>
            <pre>{show_json(@diff["output_schema"]["to"])}</pre>
            <details :if={@diff["output_schema"]["from"]} class="ab-var">
              <summary>As live</summary>
              <pre>{show_json(@diff["output_schema"]["from"])}</pre>
            </details>
          </div>

          <%!-- The prompt: what moved, line by line, with the whole thing
                behind a disclosure for when a line needs its surroundings. --%>
          <div :if={@prompt_diff} class="ab-var">
            <div class="ab-item-head">
              <span class="ab-facet-label">System prompt</span>
              <span class="ab-mono ab-desc">
                +{@prompt_diff.summary.added} &minus;{@prompt_diff.summary.removed} lines
              </span>
            </div>
            <%!-- One interpolation per line and no whitespace around it: the
                  block is `pre-wrap`, so markup laid out over several lines
                  would print its own indentation. --%>
            <div class="ab-diff">
              <div :for={{op, line} <- @prompt_diff.ops} class={"ab-diff-" <> to_string(op)}>{diff_line(op, line)}</div>
            </div>
            <details class="ab-var">
              <summary>Full prompt as proposed</summary>
              <pre>{@diff["system_prompt"]["to"]}</pre>
            </details>
            <details :if={@diff["system_prompt"]["from"]} class="ab-var">
              <summary>Full prompt as live</summary>
              <pre>{@diff["system_prompt"]["from"]}</pre>
            </details>
          </div>

          <%!-- A composition's candidate, as it would run: the whole arrangement,
                since a reviewer approves an order and a set of hand-offs. --%>
          <div :if={@kind == :composition && @diff && @diff["to"] != []} class="ab-scroll" style="margin-top:.8rem">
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
          <p :if={@radius.compositions == [] and @radius.tools == []} class="ab-empty">
            Nothing else uses this agent.
          </p>
          <p :if={@radius.compositions != []}>
            Compositions: <span class="ab-mono">{Enum.join(@radius.compositions, ", ")}</span>
            — publishing this changes those pipelines the next time they are republished.
          </p>
          <p :if={@radius.tools != []}>
            Tools: <span class="ab-mono">{Enum.join(@radius.tools, ", ")}</span>
          </p>
        </div>

        <div class="ab-card">
          <h2>Evidence</h2>
          <p :if={@required_cases == []} class="ab-empty">
            This {if @kind == :composition, do: "composition", else: "agent"} has no required test cases.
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
          <p :if={@stale_approvals != [] and @selected.status == "approved"} class="ab-desc" style="padding-left:0">
            It was approved, and then the draft was edited. Approving again is
            what makes the approval about what would actually ship.
          </p>

          <%!-- A settled request: what happened, and nothing to click. --%>
          <p :if={@selected.status == "published"}>
            <span class="ab-pill ok">published</span>
            by <span class="ab-mono">{Actors.label(@selected.published_by)}</span>
            <span :if={@selected.published_at} class="ab-mono ab-desc">
              {Calendar.strftime(@selected.published_at, "%Y-%m-%d %H:%M")}
            </span>
          </p>
          <p :if={@selected.status in ["withdrawn", "rejected"]} class="ab-empty">
            This request was {@selected.status}. Nothing more happens to it.
          </p>
          <p :if={@selected.status == "draft"} class="ab-empty">
            Changes were requested. The author edits the draft and proposes again.
          </p>

          <%= if @selected.status in ["open", "approved"] do %>
            <p :if={@blockers == []}>
              Nothing is blocking this.
            </p>
            <ul :if={@blockers != []}>
              <li :for={blocker <- @blockers}>{explain(blocker)}</li>
            </ul>
            <p :if={@actions.approve_note} class="ab-desc" style="padding-left:0">{@actions.approve_note}</p>
            <p :if={@actions.approved_by_me?}><span class="ab-pill ok">you approved this</span></p>

            <div class="ab-row">
              <button :if={@actions.approve?} phx-click="approve" phx-value-id={@selected.id} class="ab-primary">
                Approve
              </button>
              <button :if={@actions.publish?} phx-click="publish" phx-value-id={@selected.id} class="ab-primary">
                Publish
              </button>
              <button :if={@actions.request_changes?} phx-click="toggle_request_changes">
                Request Changes
              </button>
              <button :if={@actions.withdraw?} phx-click="withdraw" phx-value-id={@selected.id}>
                Withdraw
              </button>
              <button :if={@actions.break_glass?} phx-click="toggle_break_glass" class="ab-danger">
                Break Glass
              </button>
            </div>
          <% end %>

          <form :if={@request_changes_open} phx-submit="request_changes" style="margin-top:.9rem">
            <p>Sends the request back to its author with what to change.</p>
            <span class="ab-row">
              <input name="comment" placeholder="What needs to change" required style="width:26rem" />
              <button type="submit">Send Back</button>
            </span>
          </form>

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

  # Tools, middleware, fallback models and subagents all diff to the same
  # shape, so they read the same way: what was added, what was removed, or
  # that only the order moved.
  attr(:label, :string, required: true)
  attr(:change, :any, default: nil)

  defp list_change(assigns) do
    ~H"""
    <div :if={is_map(@change)} class="ab-var">
      <span class="ab-facet-label">{@label}</span>
      <p :if={@change["reordered"]} class="ab-mono">
        reordered: {Enum.join(@change["order"] || [], ", ")}
      </p>
      <ul :if={not @change["reordered"]} class="ab-items">
        <li :for={name <- @change["added"] || []}>
          <span class="ab-item-head">
            <span class="ab-pill ok">added</span>
            <span class="ab-mono">{name}</span>
          </span>
        </li>
        <li :for={name <- @change["removed"] || []}>
          <span class="ab-item-head">
            <span class="ab-pill err">removed</span>
            <span class="ab-mono">{name}</span>
          </span>
        </li>
      </ul>
    </div>
    """
  end

  defp label_for("tools"), do: "Tools"
  defp label_for("middleware"), do: "Middleware"
  defp label_for("fallback_models"), do: "Fallback models"
  defp label_for("subagents"), do: "Sub-agents"

  defp variable_class("added"), do: "ok"
  defp variable_class("removed"), do: "err"
  defp variable_class(_change), do: "warn"

  defp show(nil), do: "—"
  defp show(value) when is_binary(value), do: value
  defp show(value), do: inspect(value)

  defp show_json(nil), do: "—"

  defp show_json(value) do
    case Jason.encode(value, pretty: true) do
      {:ok, encoded} -> encoded
      _ -> inspect(value, pretty: true)
    end
  end

  defp diff_line(:skip, count), do: "⋯ #{count} unchanged lines"
  defp diff_line(op, line), do: marker(op) <> line

  defp marker(:eq), do: "  "
  defp marker(:del), do: "- "
  defp marker(:ins), do: "+ "

  defp status_class("published"), do: "ok"
  defp status_class("approved"), do: "ok"
  defp status_class("rejected"), do: "err"
  defp status_class("withdrawn"), do: "mute"
  defp status_class(_), do: "warn"
end

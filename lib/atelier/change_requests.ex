defmodule Atelier.ChangeRequests do
  @moduledoc """
  The in-app pull request: the only path from an edited draft to production.

  Replacing a git pipeline with a database removed the one mandatory human check
  on production prompt behaviour. This puts it back, in the place where the
  editing now happens.

  A request proposes an agent's draft or a composition's draft. The gate is the
  same for both — an author cannot approve their own, an approval binds to
  the content hash, publishing is a separate act — and what differs is only
  what is read to check it: an agent's definition, or a composition's topology.

  ## The rules that matter

  **An author cannot approve their own change.** Everything else here is
  convenience; this is the gate. It is enforced on the approval itself, not on
  the UI that offers it.

  **An approval binds to content, not to a request.** Approvals record the
  definition hash they approved, so editing the candidate afterwards silently
  invalidates them — the thing approved has to be the thing that ships, and
  "approved" drifting away from "what is live" is exactly the failure a review
  gate exists to prevent.

  **Approving is not publishing.** They are separate acts, so an approved change
  can wait for a window instead of landing the instant someone clicks approve.

  **A required failing test blocks the publish**, not the approval. A reviewer may
  well approve a change whose suite is still running.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Actor
  alias Atelier.Actors
  alias Atelier.Config
  alias Atelier.Context
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Middleware
  alias Atelier.Compositions
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Composition
  alias Atelier.Schema.CompositionVersion
  alias Atelier.Schema.ChangeRequest
  alias Atelier.Schema.ChangeRequestEvent
  alias Atelier.Schema.TestRun
  alias Atelier.Schema.Version
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tools

  @doc "Change requests for an agent, newest first."
  @spec list(String.t(), keyword()) :: [ChangeRequest.t()]
  def list(agent_id, opts \\ []), do: list_for(Subject.agent(agent_id), opts)

  @doc "Change requests for a subject — an agent or a composition — newest first."
  @spec list_for(Subject.t(), keyword()) :: [ChangeRequest.t()]
  def list_for(%Subject{} = subject, opts \\ []) do
    query = from(c in ChangeRequest, order_by: [desc: c.inserted_at])

    query =
      case subject do
        %Subject{kind: :composition, id: id} -> from(c in query, where: c.composition_id == ^id)
        %Subject{kind: :agent, id: id} -> from(c in query, where: c.agent_id == ^id)
        _ -> from(c in query, where: false)
      end

    query =
      case Keyword.get(opts, :status) do
        nil -> query
        status -> from(c in query, where: c.status == ^status)
      end

    repo().all(query)
  end

  @doc "One change request, or nil."
  @spec get(String.t()) :: ChangeRequest.t() | nil
  def get(id), do: repo().get(ChangeRequest, id)

  @doc """
  The status as it stands, which is not always the one stored.

  A request approved and then edited is no longer approved — the approval
  named a hash the candidate no longer has — but nothing writes that back,
  because the edit happens in the draft editor and knows nothing about
  requests. Every gate already reads the hashes; this is the same answer
  for a screen, so a chip cannot say "approved" about something that
  cannot publish.
  """
  @spec status(ChangeRequest.t()) :: String.t()
  def status(%ChangeRequest{status: "approved"} = change_request) do
    if approved?(change_request), do: "approved", else: "open"
  end

  def status(%ChangeRequest{status: status}), do: status

  @doc """
  The request still in play that proposes `version_id`, or nil.

  What stops a draft being deleted out from under the request that proposed
  it: the version row is the candidate, and deleting it leaves a request
  that can never publish and cannot say why.
  """
  @spec open_for_version(String.t() | nil) :: ChangeRequest.t() | nil
  def open_for_version(nil), do: nil

  def open_for_version(version_id) do
    ChangeRequest
    |> from(where: [candidate_version_id: ^version_id])
    |> repo().all()
    |> Enum.find(&ChangeRequest.open?/1)
  end

  @doc "The append-only trail for a request, oldest first."
  @spec events(ChangeRequest.t()) :: [ChangeRequestEvent.t()]
  def events(%ChangeRequest{id: id}) do
    repo().all(
      from(e in ChangeRequestEvent,
        where: e.change_request_id == ^id,
        order_by: [asc: e.inserted_at]
      )
    )
  end

  @doc """
  Open a request proposing the agent's current draft.

  The draft becomes `proposed` — still editable, but no longer just somebody's
  scratch copy.
  """
  @spec open(Agent.t() | Composition.t(), Actor.t(), map()) ::
          {:ok, ChangeRequest.t()} | {:error, term()}
  def open(%Agent{} = agent, %Actor{} = actor, attrs) do
    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      is_nil(agent.draft_version_id) ->
        {:error, :no_draft}

      true ->
        do_open(%{subject: "agent", agent_id: agent.id}, agent, actor, attrs)
    end
  end

  # A composition's draft takes the same door. Its base is nil for one authored
  # in the builder that has never been published.
  def open(%Composition{} = composition, %Actor{} = actor, attrs) do
    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      is_nil(composition.draft_version_id) ->
        {:error, :no_draft}

      true ->
        do_open(
          %{subject: "composition", composition_id: composition.id},
          composition,
          actor,
          attrs
        )
    end
  end

  defp do_open(owner, record, actor, attrs) do
    # One transaction: a request with no "opened" event has no author and no
    # timestamp in its own history, and the history is what the audit reads.
    repo().transaction(fn ->
      %ChangeRequest{}
      |> ChangeRequest.changeset(
        Map.merge(owner, %{
          title: attrs[:title] || attrs["title"],
          description: attrs[:description] || attrs["description"],
          candidate_version_id: record.draft_version_id,
          base_version_id: record.active_version_id,
          target_environment: attrs[:target_environment] || attrs["target_environment"],
          status: "open",
          author_id: actor.id,
          opened_at: DateTime.utc_now()
        })
      )
      |> repo().insert()
      |> case do
        {:ok, change_request} ->
          record(change_request, actor, "opened", nil)
          change_request

        {:error, reason} ->
          repo().rollback(reason)
      end
    end)
  end

  @doc """
  Approve a request.

  Refused for the author, for an actor without the permission, and for anyone
  who is not an identified person — an approval by "whoever held the shared
  secret" is not an approval.

  The author refusal is lifted where `config :atelier, allow_self_approval: true`
  — a development convenience, so one person can drive a change end to end
  without a second account. It is off by default and must never be set in a
  deployed environment: self-approval is exactly the gate this exists to hold.
  """
  @spec approve(ChangeRequest.t(), Actor.t(), String.t() | nil) ::
          {:ok, ChangeRequest.t()} | {:error, term()}
  def approve(%ChangeRequest{} = change_request, %Actor{} = actor, comment \\ nil) do
    cond do
      not Actor.identified?(actor) ->
        {:error, :not_a_person}

      not Actor.can?(actor, :approve) ->
        {:error, :forbidden}

      actor.id == change_request.author_id and not self_approval_allowed?() ->
        {:error, :author_cannot_approve}

      change_request.status not in ["open", "approved"] ->
        {:error, {:wrong_status, change_request.status}}

      true ->
        do_approve(change_request, actor, comment)
    end
  end

  defp self_approval_allowed?, do: Application.get_env(:atelier, :allow_self_approval, false)

  defp do_approve(change_request, actor, comment) do
    hash = candidate_hash(change_request)

    # One transaction: the event carries the hash the approval applies to, and
    # `approvals/1` reads the events rather than the status. A status without its
    # event is a request that reads approved and is not, and the publish gate
    # would refuse it with no way to see why.
    repo().transaction(fn ->
      record(change_request, actor, "approve", comment, hash)

      case transition(change_request, "approved") do
        {:ok, change_request} -> change_request
        {:error, reason} -> repo().rollback(reason)
      end
    end)
  end

  @doc """
  Whether this request currently carries a valid approval.

  "Currently" is the load-bearing word: an approval names the definition hash it
  approved, so a candidate edited since is unapproved again. There is no way to
  edit a change into production behind an approval someone already gave.
  """
  @spec approved?(ChangeRequest.t()) :: boolean()
  def approved?(%ChangeRequest{} = change_request) do
    approvals(change_request) != []
  end

  @doc "The approvals that still apply to the candidate as it stands."
  @spec approvals(ChangeRequest.t()) :: [ChangeRequestEvent.t()]
  def approvals(%ChangeRequest{} = change_request) do
    hash = candidate_hash(change_request)

    change_request
    |> events()
    |> Enum.filter(&(&1.type == "approve" and &1.definition_hash == hash))
  end

  @doc "Approvals that no longer apply because the candidate changed after them."
  @spec stale_approvals(ChangeRequest.t()) :: [ChangeRequestEvent.t()]
  def stale_approvals(%ChangeRequest{} = change_request) do
    hash = candidate_hash(change_request)

    change_request
    |> events()
    |> Enum.filter(&(&1.type == "approve" and &1.definition_hash != hash))
  end

  @doc "Ask the author for changes, returning the request to draft."
  @spec request_changes(ChangeRequest.t(), Actor.t(), String.t()) ::
          {:ok, ChangeRequest.t()} | {:error, term()}
  def request_changes(%ChangeRequest{} = change_request, %Actor{} = actor, comment) do
    if Actor.can?(actor, :approve) do
      record(change_request, actor, "request_changes", comment)
      transition(change_request, "draft")
    else
      {:error, :forbidden}
    end
  end

  @doc "Leave a comment. Any actor who can view may."
  @spec comment(ChangeRequest.t(), Actor.t(), String.t()) :: {:ok, ChangeRequestEvent.t()}
  def comment(%ChangeRequest{} = change_request, %Actor{} = actor, body) do
    {:ok, record(change_request, actor, "comment", body)}
  end

  @doc "Withdraw a request the author no longer wants."
  @spec withdraw(ChangeRequest.t(), Actor.t()) :: {:ok, ChangeRequest.t()} | {:error, term()}
  def withdraw(%ChangeRequest{} = change_request, %Actor{} = actor) do
    if actor.id == change_request.author_id or Actor.can?(actor, :approve) do
      record(change_request, actor, "withdraw", nil)
      transition(change_request, "withdrawn")
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Whether the live version has moved since this request was opened.

  A stale request would publish a candidate built from a base nobody is running
  any more, quietly reverting whatever landed in between.
  """
  @spec stale?(ChangeRequest.t()) :: boolean()
  def stale?(%ChangeRequest{subject: "composition"} = change_request) do
    case composition(change_request) do
      nil -> false
      composition -> composition.active_version_id != change_request.base_version_id
    end
  end

  def stale?(%ChangeRequest{} = change_request) do
    case agent(change_request) do
      nil -> false
      agent -> agent.active_version_id != change_request.base_version_id
    end
  end

  @doc """
  Everything else this change would affect.

  A change to a shared component ships to every one of its users at once, and a
  reviewer should not have to discover that from memory. Reports the agents that
  delegate to this one and the tools whose contracts it names.
  """
  @spec blast_radius(ChangeRequest.t()) :: %{tools: [String.t()], compositions: [String.t()]}
  def blast_radius(%ChangeRequest{subject: "composition"}), do: %{tools: [], compositions: []}

  def blast_radius(%ChangeRequest{} = change_request) do
    case candidate_definition(change_request) do
      {:ok, definition} ->
        %{tools: definition.tools, compositions: compositions_using(change_request.agent_id)}

      _ ->
        %{tools: [], compositions: []}
    end
  end

  defp compositions_using(agent_id) do
    case repo().get(Agent, agent_id) do
      nil ->
        []

      agent ->
        for composition <- Atelier.Compositions.list(),
            version = Atelier.Compositions.active_version(composition.key),
            version != nil,
            Enum.any?(
              Atelier.Compositions.Topology.nodes(version.topology),
              &(&1["agent_key"] == agent.key)
            ),
            do: composition.key
    end
  end

  @doc """
  Why this request cannot be published right now, as a list.

  A list rather than a boolean so the screen can say what to do about it. Empty
  means publishable.
  """
  @spec blockers(ChangeRequest.t(), Actor.t()) :: [atom() | {atom(), term()}]
  def blockers(%ChangeRequest{} = change_request, %Actor{} = actor) do
    []
    |> add_unless(Actor.can?(actor, :publish), :no_publish_permission)
    |> add_unless(
      change_request.status in ["open", "approved"],
      {:wrong_status, change_request.status}
    )
    |> add_unless(approved?(change_request), :not_approved)
    |> add_unless(not stale?(change_request), :stale)
    |> add_unless(required_tests_pass?(change_request), :required_tests_failing)
    |> add_subject_blockers(change_request)
    |> Enum.reverse()
  end

  defp add_subject_blockers(blockers, %ChangeRequest{subject: "composition"} = change_request),
    do: add_node_blockers(blockers, change_request)

  defp add_subject_blockers(blockers, change_request) do
    blockers
    |> add_context_blocker(change_request)
    |> add_placeholder_blocker(change_request)
    |> add_tool_blocker(change_request)
  end

  # A middleware option naming a variable the definition does not declare
  # would reach the middleware unfilled.
  defp add_placeholder_blocker(blockers, change_request) do
    case candidate(change_request) do
      nil ->
        blockers

      definition ->
        case Context.undeclared_placeholders(definition) do
          [] -> blockers
          names -> [{:undeclared_middleware_variables, names} | blockers]
        end
    end
  end

  # A composition whose node names an agent nothing can resolve would run as far
  # as that node and stop. Knowable at publish time, so refused there.
  defp add_node_blockers(blockers, change_request) do
    blockers =
      case unresolvable_nodes(change_request) do
        [] -> blockers
        names -> [{:unresolvable_nodes, names} | blockers]
      end

    case unknown_verifications(change_request) do
      [] -> blockers
      names -> [{:unknown_verifications, names} | blockers]
    end
  end

  @doc """
  Verifications a composition candidate names that the host does not offer.

  Empty when the host lists none: a host that has not said what it checks
  is not thereby wrong about every name.
  """
  @spec unknown_verifications(ChangeRequest.t()) :: [String.t()]
  def unknown_verifications(%ChangeRequest{subject: "composition"} = change_request) do
    offered = Atelier.Engine.Host.verifications() |> Enum.map(& &1.name)

    case {offered, candidate_composition_version(change_request)} do
      {[], _} ->
        []

      {_, nil} ->
        []

      {offered, version} ->
        for node <- Atelier.Compositions.Topology.nodes(version.topology),
            is_binary(node["verify"]),
            node["verify"] not in offered,
            do: "#{node["label"] || node["agent_key"]}: #{node["verify"]}"
    end
  end

  def unknown_verifications(%ChangeRequest{}), do: []

  @doc "Nodes of a composition candidate whose agent version cannot be resolved."
  @spec unresolvable_nodes(ChangeRequest.t()) :: [String.t()]
  def unresolvable_nodes(%ChangeRequest{subject: "composition"} = change_request) do
    case candidate_composition_version(change_request) do
      nil ->
        []

      version ->
        for node <- Atelier.Compositions.Topology.nodes(version.topology),
            match?({:error, _}, Compositions.resolve_node(version, node)),
            do: node["label"] || node["agent_key"]
    end
  end

  def unresolvable_nodes(%ChangeRequest{}), do: []

  # A declared variable the call site cannot supply will render blank on every
  # request, forever. That is knowable now and expensive to discover later — the
  # prompt still looks right in the editor, and the gap only shows up in a log
  # nobody is reading yet.
  defp add_context_blocker(blockers, change_request) do
    case unsatisfiable_context(change_request) do
      [] -> blockers
      names -> [{:unsatisfiable_context, names} | blockers]
    end
  end

  # A tool nothing implements is not a degraded agent, it is a broken one: the
  # model is offered a capability, calls it, and the call fails. The draft editor
  # has always said "cannot be published" about this; until now only the editor
  # believed it, and the gate the publish actually consults did not.
  defp add_tool_blocker(blockers, change_request) do
    blockers =
      case unimplemented_tools(change_request) do
        [] -> blockers
        names -> [{:unimplemented_tools, names} | blockers]
      end

    # Separate from the above, and worth separating: a tool nobody wrote and a
    # tool written differently from its contract are different problems with
    # different fixes, and collapsing them into "broken tool" would tell the
    # reviewer neither.
    blockers =
      case unfulfilled_tools(change_request) do
        [] -> blockers
        names -> [{:unfulfilled_tools, names} | blockers]
      end

    add_middleware_blockers(blockers, change_request)
  end

  # A definition naming middleware nothing implements is a definition that
  # cannot run. There is no matching check for middleware a definition *omits*:
  # the one entry that used to be mandatory is the capture middleware, and the
  # runtime now adds that to every agent it builds, so a definition can no
  # longer leave it out — there is nothing left for a gate to protect.
  defp add_middleware_blockers(blockers, change_request) do
    case candidate(change_request) do
      nil ->
        blockers

      definition ->
        case Middleware.unimplemented(definition.middleware) do
          [] -> blockers
          names -> [{:unimplemented_middleware, names} | blockers]
        end
    end
  end

  @doc """
  Tools this candidate names whose implementation does not fulfil their contract.

  See `Atelier.Tools.Fulfilment` for what counts as a breach.
  """
  @spec unfulfilled_tools(ChangeRequest.t()) :: [String.t()]
  def unfulfilled_tools(%ChangeRequest{} = change_request) do
    case candidate(change_request) do
      nil -> []
      definition -> Tools.unfulfilled(definition.tools)
    end
  end

  @doc """
  Tools this candidate names that nothing implements on this node.

  "On this node" is the honest scope: `Atelier.Tools.Registry` answers for
  the running system, so this is a check against where the publish is happening.
  A cluster whose nodes disagree about what is implemented has a bigger problem
  than this gate can see.
  """
  @spec unimplemented_tools(ChangeRequest.t()) :: [String.t()]
  def unimplemented_tools(%ChangeRequest{} = change_request) do
    case candidate(change_request) do
      nil -> []
      definition -> definition.tools |> Tools.unimplemented() |> Enum.sort()
    end
  end

  @doc """
  Context variables this candidate declares that its call site cannot supply.

  Empty when the host has declared nothing for this agent. See
  `Atelier.Context.Registry`.
  """
  @spec unsatisfiable_context(ChangeRequest.t()) :: [String.t()]
  def unsatisfiable_context(%ChangeRequest{} = change_request) do
    case candidate(change_request) do
      nil -> []
      definition -> Context.unsatisfiable(definition)
    end
  end

  # Both definition-level blockers read the same candidate. A candidate that
  # cannot be loaded or parsed blocks nothing here: an unreadable version already
  # fails elsewhere, and reporting it a second time as the wrong problem helps
  # nobody.
  defp candidate(%ChangeRequest{candidate_version_id: nil}), do: nil

  defp candidate(%ChangeRequest{} = change_request) do
    case candidate_definition(change_request) do
      {:ok, definition} -> definition
      _ -> nil
    end
  end

  defp add_unless(list, true, _blocker), do: list
  defp add_unless(list, false, blocker), do: [blocker | list]

  @doc """
  Whether the required cases pass for this candidate.

  `true` when an agent has no required cases: an agent nobody has written a
  blocking test for is not thereby blocked. The screen says so separately, which
  is the honest way to surface an absence — refusing to publish would punish the
  wrong thing, and passing silently would hide it.
  """
  @spec required_tests_pass?(ChangeRequest.t()) :: boolean()
  def required_tests_pass?(%ChangeRequest{} = change_request) do
    case Tests.blocking(ChangeRequest.subject(change_request)) do
      [] -> true
      _ -> latest_test_run_clean?(change_request)
    end
  end

  defp latest_test_run_clean?(%ChangeRequest{test_run_id: nil}), do: false

  defp latest_test_run_clean?(%ChangeRequest{} = change_request) do
    case repo().get(TestRun, change_request.test_run_id) do
      nil ->
        false

      test_run ->
        # The evidence has to be about the candidate. A green suite for a
        # different definition is not evidence about this one.
        TestRun.publishable?(test_run) and
          test_run.definition_hash == candidate_hash(change_request)
    end
  end

  @doc """
  Attach a suite result to the request as its evidence.

  A partial run — a selection of cases rather than the suite — is refused. It
  is a fine thing to run while iterating and a useless thing to stand behind:
  green for the two cases somebody picked says nothing about the rest.
  """
  @spec attach_test_run(ChangeRequest.t(), String.t()) ::
          {:ok, ChangeRequest.t()} | {:error, term()}
  def attach_test_run(%ChangeRequest{} = change_request, test_run_id) do
    case repo().get(TestRun, test_run_id) do
      nil ->
        {:error, :no_such_test_run}

      %TestRun{partial: true} ->
        {:error, :partial_run}

      _test_run ->
        change_request
        |> ChangeRequest.changeset(%{test_run_id: test_run_id})
        |> repo().update()
    end
  end

  @doc false
  @spec record(ChangeRequest.t(), Actor.t(), String.t(), String.t() | nil, String.t() | nil) ::
          ChangeRequestEvent.t()
  def record(change_request, actor, type, body, hash \\ nil) do
    # Every change-request action funnels through here, which makes it the one
    # place that needs to know what an actor is called.
    Actors.remember(actor)

    %ChangeRequestEvent{}
    |> ChangeRequestEvent.changeset(%{
      change_request_id: change_request.id,
      type: type,
      actor_id: actor.id,
      body: body,
      definition_hash: hash
    })
    |> repo().insert!()
  end

  @doc false
  def transition(change_request, status) do
    change_request
    |> ChangeRequest.changeset(%{status: status})
    |> repo().update()
  end

  @doc "The candidate's definition. An agent's request only; a composition has a topology instead."
  @spec candidate_definition(ChangeRequest.t()) :: {:ok, Definition.t()} | {:error, term()}
  def candidate_definition(%ChangeRequest{subject: "composition"}), do: {:error, :not_an_agent}

  def candidate_definition(%ChangeRequest{candidate_version_id: id}) do
    case repo().get(Version, id) do
      nil -> {:error, :not_found}
      version -> Definition.from_map(version.definition)
    end
  end

  @doc "A composition request's candidate version, or nil."
  @spec candidate_composition_version(ChangeRequest.t()) :: CompositionVersion.t() | nil
  def candidate_composition_version(%ChangeRequest{
        subject: "composition",
        candidate_version_id: id
      }),
      do: repo().get(CompositionVersion, id)

  def candidate_composition_version(%ChangeRequest{}), do: nil

  @doc "The candidate's content hash, or nil."
  @spec candidate_hash(ChangeRequest.t()) :: String.t() | nil
  def candidate_hash(%ChangeRequest{subject: "composition"} = change_request) do
    case candidate_composition_version(change_request) do
      nil -> nil
      version -> version.content_hash
    end
  end

  def candidate_hash(%ChangeRequest{candidate_version_id: id}) do
    case repo().get(Version, id) do
      nil -> nil
      version -> version.content_hash
    end
  end

  @doc """
  The structural diff a reviewer reads: base against candidate.

  An agent's is `Atelier.Definition.Diff`; a composition's is `Atelier.Compositions.Diff`.
  Both carry `"identical"` and `"changed"`, which is what the review screen
  reads first.
  """
  @spec review_diff(ChangeRequest.t()) :: map() | nil
  def review_diff(%ChangeRequest{subject: "composition"} = change_request) do
    case candidate_composition_version(change_request) do
      nil ->
        nil

      candidate ->
        base =
          case change_request.base_version_id &&
                 repo().get(CompositionVersion, change_request.base_version_id) do
            %CompositionVersion{topology: topology} ->
              Atelier.Compositions.Topology.nodes(topology)

            _ ->
              nil
          end

        Compositions.diff(candidate.pattern, base, candidate.topology)
    end
  end

  def review_diff(%ChangeRequest{} = change_request) do
    with {:ok, candidate} <- candidate_definition(change_request),
         {:ok, base} <- base_definition(change_request) do
      Definition.Diff.compare(base, candidate)
    else
      _ -> nil
    end
  end

  # No base is an authored agent's first publish: everything is new.
  defp base_definition(%ChangeRequest{base_version_id: nil}), do: {:ok, nil}

  defp base_definition(%ChangeRequest{base_version_id: id}) do
    case repo().get(Version, id) do
      nil -> {:error, :not_found}
      version -> Definition.from_map(version.definition)
    end
  end

  @doc false
  def agent(%ChangeRequest{agent_id: nil}), do: nil
  def agent(%ChangeRequest{agent_id: id}), do: repo().get(Agent, id)

  @doc false
  def composition(%ChangeRequest{composition_id: nil}), do: nil
  def composition(%ChangeRequest{composition_id: id}), do: repo().get(Composition, id)

  @doc false
  def definitions_module, do: Definitions

  defp repo, do: Config.repo!()
end

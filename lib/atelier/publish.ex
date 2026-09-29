defmodule Atelier.Publish do
  @moduledoc """
  Freezing a candidate and making it live.

  There is exactly one way in: an approved change request. No direct publish
  path exists, and one added "to be gated later" never gets gated.

  Publishing does four things, in order, and the order matters: freeze the
  version so what ships can no longer change, record who and when, activate it,
  then tell the cluster to drop its cache. Invalidating before activating would
  race a node into re-reading the old version.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Actor
  alias Atelier.Activations
  alias Atelier.ChangeRequests
  alias Atelier.Config
  alias Atelier.Resolver
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Composition
  alias Atelier.Schema.CompositionVersion
  alias Atelier.Schema.ChangeRequest
  alias Atelier.Schema.Version

  require Logger

  @doc """
  Publish an approved change request.

  Refuses with the full list of reasons rather than the first one, so a screen
  can show everything standing in the way instead of revealing it one click at a
  time.

  `:percentage` defaults to 100 but is worth setting to 0 the first few times: a
  version that is live and routing to nobody is how the mechanism gets watched
  before it carries traffic.
  """
  @spec publish(ChangeRequest.t(), Actor.t(), keyword()) ::
          {:ok, ChangeRequest.t()} | {:error, {:blocked, list()}} | {:error, term()}
  def publish(%ChangeRequest{} = change_request, %Actor{} = actor, opts \\ []) do
    case ChangeRequests.blockers(change_request, actor) do
      [] -> do_publish(change_request, actor, opts)
      blockers -> {:error, {:blocked, blockers}}
    end
  end

  @doc """
  Publish without an approval, in an emergency.

  This exists because an incident at 3am with one person awake must not deadlock
  on quorum. The deterrent is not that it is hard — it is that it stays visible:
  a written reason, a permanent flag on the request, and a loud log line. Rare by
  design rather than by obstruction.
  """
  @spec break_glass(ChangeRequest.t(), Actor.t(), String.t(), keyword()) ::
          {:ok, ChangeRequest.t()} | {:error, term()}
  def break_glass(%ChangeRequest{} = change_request, %Actor{} = actor, reason, opts \\ []) do
    cond do
      not Actor.can?(actor, :publish) ->
        {:error, :forbidden}

      not is_binary(reason) or String.trim(reason) == "" ->
        {:error, :reason_required}

      true ->
        Logger.error(
          "[atelier] BREAK-GLASS publish of #{change_request.id} by #{actor.id}: #{reason}"
        )

        ChangeRequests.record(change_request, actor, "break_glass", reason)

        change_request
        |> ChangeRequest.changeset(%{break_glass: true, break_glass_reason: reason})
        |> repo().update!()
        |> do_publish(actor, opts)
    end
  end

  @doc """
  Roll back to a previously published version.

  **No approval required.** Reverting to something that was already approved and
  already ran is not a new change, and requiring quorum to undo a bad publish
  makes the outage longer — which is the opposite of what a review gate is for.
  Audited like everything else.
  """
  @spec rollback(Agent.t(), Version.t(), Actor.t(), keyword()) ::
          {:ok, Agent.t()} | {:error, term()}
  def rollback(%Agent{} = agent, %Version{} = version, %Actor{} = actor, opts \\ []) do
    cond do
      not Actor.can?(actor, :publish) ->
        {:error, :forbidden}

      version.status != "published" ->
        {:error, {:not_published, version.status}}

      true ->
        Logger.warning("[atelier] rollback of #{agent.key} to v#{version.version} by #{actor.id}")

        transaction(fn ->
          agent
          |> activate(version, actor,
            reason: Keyword.get(opts, :reason, "rollback"),
            percentage: Keyword.get(opts, :percentage, 100)
          )
          |> commit_or_rollback()
          |> then(&{&1, [agent.key]})
        end)
        |> invalidate_after()
    end
  end

  # A composition publishes the same way, minus the activation record and the
  # percentage — it is either the live arrangement or it is not. The agents its
  # nodes pin are invalidated because a host resolves a node's definition
  # through the composition, and a cache holding the old pin would keep running
  # it.
  defp do_publish(%ChangeRequest{subject: "composition"} = change_request, actor, _opts) do
    with %Composition{} = composition <- ChangeRequests.composition(change_request),
         %CompositionVersion{} = candidate <-
           repo().get(CompositionVersion, change_request.candidate_version_id) do
      published_keys = fn published ->
        published.topology |> Atelier.Compositions.Topology.nodes() |> Enum.map(& &1["agent_key"])
      end

      transaction(fn ->
        published =
          candidate
          |> CompositionVersion.changeset(%{
            status: "published",
            published_at: DateTime.utc_now(),
            published_by: actor.id
          })
          |> repo().update!()

        {:ok, _composition} =
          composition
          |> Composition.changeset(%{active_version_id: published.id, draft_version_id: nil})
          |> repo().update()

        ChangeRequests.record(change_request, actor, "publish", nil, published.content_hash)

        change_request
        |> ChangeRequest.changeset(%{
          status: "published",
          published_at: DateTime.utc_now(),
          published_by: actor.id
        })
        |> commit_or_rollback()
        |> then(&{&1, published_keys.(published)})
      end)
      |> invalidate_after()
    else
      _ -> {:error, :not_found}
    end
  end

  defp do_publish(change_request, actor, opts) do
    with %Agent{} = agent <- ChangeRequests.agent(change_request),
         %Version{} = candidate <- repo().get(Version, change_request.candidate_version_id) do
      transaction(fn ->
        published =
          candidate
          |> Version.changeset(%{
            status: "published",
            published_at: DateTime.utc_now(),
            published_by: actor.id,
            approved_by: approver(change_request)
          })
          |> repo().update!()

        {:ok, _agent} =
          activate(agent, published, actor,
            reason: "published #{change_request.title}",
            percentage: Keyword.get(opts, :percentage, 100)
          )

        ChangeRequests.record(change_request, actor, "publish", nil, published.content_hash)

        change_request
        |> ChangeRequest.changeset(%{
          status: "published",
          published_at: DateTime.utc_now(),
          published_by: actor.id
        })
        |> commit_or_rollback()
        |> then(&{&1, [agent.key]})
      end)
      |> invalidate_after()
    else
      _ -> {:error, :not_found}
    end
  end

  # The writes only. Invalidation is the caller's, after the commit — see
  # `invalidate_after/1`.
  defp activate(agent, version, actor, opts) do
    {:ok, _activation} =
      Activations.activate(agent.id, version.id,
        percentage: Keyword.get(opts, :percentage, 100),
        actor_id: actor.id,
        reason: Keyword.get(opts, :reason)
      )

    agent
    |> Agent.changeset(%{
      active_version_id: version.id,
      draft_version_id: nil,
      draft_held_by: nil,
      draft_held_at: nil
    })
    |> repo().update()
  end

  # A publish is four or five writes — the version, the activation, the agent's
  # pointer, the audit event, the request itself — and it used to be four or five
  # statements. A failure in the middle left a version marked published that
  # nothing routed to, or a live version whose request still read "approved".
  # Either is a state no screen expects and no rollback undoes.
  defp transaction(fun), do: repo().transaction(fun)

  # A changeset result, inside a transaction, as a value or a rollback. Keeps the
  # `{:error, changeset}` the callers' specs promise rather than raising.
  defp commit_or_rollback(%Ecto.Changeset{} = changeset),
    do: changeset |> repo().update() |> commit_or_rollback()

  defp commit_or_rollback({:ok, record}), do: record
  defp commit_or_rollback({:error, reason}), do: repo().rollback(reason)

  # Cache invalidation is a PubSub broadcast, so it has to happen after the
  # commit and not at all if there was none: a node that acted on an
  # invalidation for a publish that rolled back would re-read the same row and
  # cache it again, which is harmless, but ordering the other way round is not —
  # it would race a node into re-reading the version on its way out.
  defp invalidate_after({:ok, {record, keys}}) do
    Enum.each(keys, &Resolver.invalidate/1)
    {:ok, record}
  end

  defp invalidate_after({:error, reason}), do: {:error, reason}

  defp approver(change_request) do
    case ChangeRequests.approvals(change_request) do
      [%{actor_id: id} | _] -> id
      [] -> nil
    end
  end

  defp repo, do: Config.repo!()
end

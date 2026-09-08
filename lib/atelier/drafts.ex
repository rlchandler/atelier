defmodule Atelier.Drafts do
  @moduledoc """
  The editable copy of an agent.

  A draft is a `Version` row with status `draft`, not browser state — it survives
  a reload, and a teammate can see it. Drafts are the one mutable version:
  published ones are frozen, and that asymmetry is the point.

  **One draft per agent, with a visible holder.** Not a lock — there is no way to
  stop someone taking over, and pretending otherwise would just add a stuck state
  nobody can clear. What it does is make a collision *visible*: you find out
  someone else is editing before you start, rather than after you have both lost
  half an hour.

  ## Editing takes a person

  Every function here that writes requires an `Actor` holding `:draft`. Reading a
  draft does not — `get/1`, `holder/1`, and `definition/1` are as open as the
  screen that shows them.

  The actor is a struct rather than an id on purpose. An id alone carries no
  permissions, so accepting one would mean the *weaker* argument bought the
  *stronger* access — the caller who knew least about the user got the least
  checking. Opening a draft costs money (test runs) and takes an agent's editable
  copy out from under whoever else wanted it, which is not something a shared
  secret should be able to do.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Actor
  alias Atelier.Actors
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Version

  @doc "The open draft for an agent, or nil."
  @spec get(Agent.t()) :: Version.t() | nil
  def get(%Agent{draft_version_id: nil}), do: nil
  def get(%Agent{draft_version_id: id}), do: repo().get(Version, id)

  @doc "Who holds the open draft, and since when. `nil` when there is no draft."
  @spec holder(Agent.t()) :: %{by: String.t() | nil, at: DateTime.t() | nil} | nil
  def holder(%Agent{draft_version_id: nil}), do: nil
  def holder(%Agent{} = agent), do: %{by: agent.draft_held_by, at: agent.draft_held_at}

  @doc """
  Open a draft from the agent's live version.

  Returns `{:error, {:held_by, who}}` when someone else already has one open,
  unless `:take_over` is set. Taking over is allowed on purpose: the alternative
  is a draft nobody can reach because the person who opened it went on holiday.
  It needs the same `:draft` permission as opening one, because taking a draft
  away from a colleague is not a lesser act than starting one.
  """
  @spec open(Agent.t(), Actor.t(), keyword()) ::
          {:ok, Version.t()} | {:error, {:held_by, String.t()} | term()}
  def open(%Agent{} = agent, %Actor{} = actor, opts \\ []) do
    if Actor.can?(actor, :draft) do
      do_open(agent, actor, opts)
    else
      {:error, :forbidden}
    end
  end

  defp do_open(agent, actor, opts) do
    # The actor carries what to call them, which is the difference between
    # "Held by d5ed229e-…" and "Held by sam@example.com".
    Actors.remember(actor)
    holder = actor.id

    case {get(agent), Keyword.get(opts, :take_over, false)} do
      {nil, _} ->
        create_draft(agent, holder)

      {draft, true} ->
        {:ok, _agent} = claim(agent, holder)
        {:ok, draft}

      {draft, false} ->
        if agent.draft_held_by in [nil, holder] do
          {:ok, _agent} = claim(agent, holder)
          {:ok, draft}
        else
          {:error, {:held_by, agent.draft_held_by}}
        end
    end
  end

  @doc """
  Replace a draft's definition.

  Only a draft. Attempting this on a published version is refused rather than
  silently creating a new one, because "I edited v3" and "I made a v4" are
  different intentions and guessing between them is how history stops meaning
  anything.
  """
  @spec update(Version.t(), Definition.t(), Actor.t()) ::
          {:ok, Version.t()} | {:error, term()}
  def update(%Version{status: "draft"} = draft, %Definition{} = definition, %Actor{} = actor) do
    if Actor.can?(actor, :draft) do
      do_update(draft, definition)
    else
      {:error, :forbidden}
    end
  end

  def update(%Version{status: status}, _definition, %Actor{}),
    do: {:error, {:not_a_draft, status}}

  defp do_update(draft, definition) do
    draft
    |> Version.changeset(%{
      definition: Definition.to_map(definition),
      content_hash: Definition.content_hash(definition),
      format_version: definition.format_version
    })
    |> repo().update()
  end

  @doc "The draft's definition, or the live one when no draft is open."
  @spec definition(Agent.t()) :: {:ok, Definition.t()} | {:error, term()}
  def definition(%Agent{} = agent) do
    case get(agent) do
      nil ->
        case Definitions.active_definition(agent.key) do
          {:ok, definition, _version} ->
            {:ok, definition}

          # An authored agent whose only draft was discarded has nothing live
          # to copy; a new draft starts from nothing rather than refusing.
          {:error, :not_found} when is_nil(agent.active_version_id) ->
            {:ok, %Definition{agent_key: agent.key, name: agent.name}}

          other ->
            other
        end

      draft ->
        Definition.from_map(draft.definition)
    end
  end

  @doc """
  Discard the open draft. The live version is untouched.

  Refused while a change request proposes this draft: the request's
  candidate *is* this version row, so deleting it leaves a request that can
  never publish and cannot say why. Withdraw the request first, which is a
  decision somebody should make on purpose.
  """
  @spec discard(Agent.t(), Actor.t()) :: {:ok, Agent.t()} | {:error, term()}
  def discard(%Agent{} = agent, %Actor{} = actor) do
    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      change_request = Atelier.ChangeRequests.open_for_version(agent.draft_version_id) ->
        {:error, {:proposed, change_request.id}}

      true ->
        do_discard(agent)
    end
  end

  defp do_discard(agent) do
    case get(agent) do
      nil ->
        {:ok, agent}

      draft ->
        repo().delete!(draft)

        agent
        |> Agent.changeset(%{draft_version_id: nil, draft_held_by: nil, draft_held_at: nil})
        |> repo().update()
    end
  end

  # A new draft starts with the locked middleware present. Published versions
  # written before contracts existed keep what they have — history is not
  # rewritten — but nothing new can be authored without them, and adding them at
  # the gate would mean refusing a draft for something the author never chose.
  defp with_locked_middleware(definition) do
    missing = Atelier.Middleware.missing_locked(definition.middleware)

    %{definition | middleware: Enum.map(missing, &%{"name" => &1}) ++ definition.middleware}
  end

  defp create_draft(agent, holder) do
    with {:ok, definition} <- definition(agent),
         definition = with_locked_middleware(definition),
         {:ok, draft} <-
           Definitions.create_version(agent, definition,
             status: "draft",
             origin: "authored",
             parent_version_id: agent.active_version_id
           ),
         {:ok, _agent} <- claim(agent, holder, draft.id) do
      {:ok, draft}
    end
  end

  defp claim(agent, holder, draft_id \\ nil) do
    attrs = %{draft_held_by: holder, draft_held_at: DateTime.utc_now()}
    attrs = if draft_id, do: Map.put(attrs, :draft_version_id, draft_id), else: attrs

    agent
    |> Agent.changeset(attrs)
    |> repo().update()
  end

  defp repo, do: Config.repo!()
end

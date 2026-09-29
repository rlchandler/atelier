defmodule Atelier.Actors do
  @moduledoc """
  Turning the ids in the audit trail back into people.

  Everything here records *who* as an opaque id, because that is the only
  identifier a library can be sure a host has. The consequence is a trail nobody
  can read — "Held by d5ed229e-a61c-4fa8-80f9-261062691e2a" is complete and
  useless — so an actor's label is remembered the first time they act and looked
  up wherever an id is shown.

  Best effort by design. A label that cannot be written must not stop somebody
  opening a draft, and a label that cannot be read falls back to the id, which is
  ugly and correct.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Schema.ActorRecord

  @doc """
  Record what this actor is called, so their id can be displayed as a name later.

  Called wherever an actor acts rather than where they sign in: an id that
  appears in the trail is exactly the set of ids worth being able to read.
  """
  @spec remember(Actor.t() | nil) :: :ok
  def remember(%Actor{} = actor) do
    if Actor.identified?(actor) and is_binary(actor.name) and actor.name != "" do
      %ActorRecord{}
      |> ActorRecord.changeset(%{
        id: actor.id,
        label: actor.name,
        last_seen_at: DateTime.utc_now()
      })
      |> repo().insert(
        on_conflict: [set: [label: actor.name, last_seen_at: DateTime.utc_now()]],
        conflict_target: :id
      )
    end

    :ok
  rescue
    # Never let a display nicety break the action it was decorating.
    _ -> :ok
  end

  def remember(_actor), do: :ok

  @doc "What to call an id, falling back to the id itself."
  @spec label(String.t() | nil) :: String.t() | nil
  def label(nil), do: nil

  def label(id) when is_binary(id) do
    case repo().get(ActorRecord, id) do
      %ActorRecord{label: label} when is_binary(label) and label != "" -> label
      _ -> id
    end
  rescue
    _ -> id
  end

  @doc """
  Labels for many ids at once.

  A trail of thirty events is thirty ids, and resolving them one at a time is
  thirty queries to render one page.
  """
  @spec labels([String.t()]) :: %{String.t() => String.t()}
  def labels(ids) when is_list(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    known =
      repo().all(from(a in ActorRecord, where: a.id in ^ids, select: {a.id, a.label}))
      |> Map.new()

    Map.new(ids, fn id -> {id, Map.get(known, id) || id} end)
  rescue
    _ -> Map.new(ids, &{&1, &1})
  end

  defp repo, do: Config.repo!()
end

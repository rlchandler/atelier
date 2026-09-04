defmodule Atelier.Schema.ActorRecord do
  @moduledoc """
  What an actor id is called.

  Deliberately not a user table. The library knows nothing about accounts,
  authentication, or who exists — only that some id appeared in the trail and had
  a name attached at the time.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :string, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "atelier_actors" do
    field(:label, :string)
    field(:last_seen_at, :utc_datetime_usec)

    timestamps()
  end

  @doc false
  def changeset(record, attrs) do
    record
    |> cast(attrs, [:id, :label, :last_seen_at])
    |> validate_required([:id])
  end

  @type t :: %__MODULE__{}
end

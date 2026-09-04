defmodule Atelier.Schema.Chain do
  @moduledoc """
  An ordered pipeline of agents.

  Thin, like `Schema.Agent`: what the chain *does* lives in its versions, because
  that is the part that changes and has to be kept.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  schema "atelier_chains" do
    field(:key, :string)
    field(:name, :string)
    field(:description, :string)
    field(:active_version_id, :binary_id)
    field(:draft_version_id, :binary_id)
    field(:archived_at, :utc_datetime_usec)

    has_many(:versions, Atelier.Schema.ChainVersion, foreign_key: :chain_id)

    timestamps()
  end

  @doc false
  def changeset(chain, attrs) do
    chain
    |> cast(attrs, [
      :key,
      :name,
      :description,
      :active_version_id,
      :draft_version_id,
      :archived_at
    ])
    |> validate_required([:key])
    |> unique_constraint(:key)
  end

  @type t :: %__MODULE__{}
end

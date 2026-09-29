defmodule Atelier.Schema.Transfer do
  @moduledoc """
  One definition moved between environments.

  Recorded on both ends and in both directions. `environment_id` is nullable
  because an inbound transfer may come from a peer we have not registered — and
  "an unregistered key pushed this" is exactly the entry worth having, so it is
  written rather than dropped.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  @directions ~w(pull push received served_list served_fetch)
  @outcomes ~w(landed rejected served failed)

  schema "atelier_environment_transfers" do
    field(:environment_id, :binary_id)
    field(:environment_name, :string)

    field(:direction, :string)
    field(:agent_key, :string)
    field(:source_version, :integer)
    field(:content_hash, :string)
    field(:landed_version_id, :binary_id)

    field(:actor_id, :string)
    field(:outcome, :string)
    field(:detail, :string)

    timestamps()
  end

  @doc false
  def changeset(transfer, attrs) do
    transfer
    |> cast(attrs, [
      :environment_id,
      :environment_name,
      :direction,
      :agent_key,
      :source_version,
      :content_hash,
      :landed_version_id,
      :actor_id,
      :outcome,
      :detail
    ])
    |> validate_required([:direction, :outcome])
    |> validate_inclusion(:direction, @directions)
    |> validate_inclusion(:outcome, @outcomes)
  end

  def directions, do: @directions
  def outcomes, do: @outcomes

  @type t :: %__MODULE__{}
end

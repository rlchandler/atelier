defmodule Atelier.Schema.Activation do
  @moduledoc """
  What is live, for whom, since when.

  A rollback is a new activation rather than a deletion: "we ran v7 for three
  hours and went back" is a fact about the system, and losing it to keep the
  table tidy would be losing the only record of the incident.

  `percentage` is how a version is let out gradually. Zero is meaningful and
  useful — published, routing to nobody — which is how a publish mechanism gets
  watched before it carries traffic.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @scopes ~w(global environment account project kind)

  schema "atelier_version_activations" do
    field(:agent_id, :binary_id)
    field(:version_id, :binary_id)

    field(:scope, :string, default: "global")
    field(:scope_id, :string)
    field(:percentage, :integer, default: 100)

    field(:activated_at, :utc_datetime_usec)
    field(:activated_by, :string)
    field(:deactivated_at, :utc_datetime_usec)
    field(:reason, :string)

    timestamps()
  end

  @doc false
  def changeset(activation, attrs) do
    activation
    |> cast(attrs, [
      :agent_id,
      :version_id,
      :scope,
      :scope_id,
      :percentage,
      :activated_at,
      :activated_by,
      :deactivated_at,
      :reason
    ])
    |> validate_required([:agent_id, :version_id, :scope, :activated_at])
    |> validate_inclusion(:scope, @scopes)
    |> validate_number(:percentage, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_scope_id()
  end

  # A scoped activation with no scope id would silently behave as global, which
  # is the most dangerous possible misreading of "just for this account".
  defp validate_scope_id(changeset) do
    case {get_field(changeset, :scope), get_field(changeset, :scope_id)} do
      {"global", _} -> changeset
      {_scope, id} when is_binary(id) and id != "" -> changeset
      {scope, _} -> add_error(changeset, :scope_id, "is required for a #{scope} activation")
    end
  end

  def scopes, do: @scopes

  @type t :: %__MODULE__{}
end

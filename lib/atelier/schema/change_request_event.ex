defmodule Atelier.Schema.ChangeRequestEvent do
  @moduledoc """
  One thing that happened to a change request.

  Append-only. A review trail that can be edited into agreement with its
  conclusion is not a review trail, and the one thing an approval must survive is
  someone quietly changing what was approved.

  `definition_hash` is why an approval survives that: it binds to the content
  approved, not to the request. Edit the candidate and the approval stops
  applying, because it was an approval of something else.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  @types ~w(opened comment approve request_changes reject withdraw publish rebase break_glass)

  schema "atelier_change_request_events" do
    field(:change_request_id, :binary_id)
    field(:type, :string)
    field(:actor_id, :string)
    field(:body, :string)
    field(:definition_hash, :string)

    timestamps()
  end

  @doc false
  def changeset(event, attrs) do
    event
    |> cast(attrs, [:change_request_id, :type, :actor_id, :body, :definition_hash])
    |> validate_required([:change_request_id, :type, :actor_id])
    |> validate_inclusion(:type, @types)
  end

  def types, do: @types

  @type t :: %__MODULE__{}
end

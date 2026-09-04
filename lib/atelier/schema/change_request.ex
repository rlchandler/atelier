defmodule Atelier.Schema.ChangeRequest do
  @moduledoc """
  A proposal to move an agent from its live version to a candidate.

  The in-app pull request, and the only route to production. `status` is a
  summary of the event trail rather than the trail itself — the events are what
  actually happened, and this is the convenience index over them.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(draft open approved published rejected withdrawn)

  schema "atelier_change_requests" do
    field(:agent_id, :binary_id)
    field(:title, :string)
    field(:description, :string)

    field(:candidate_version_id, :binary_id)
    field(:base_version_id, :binary_id)
    field(:target_environment, :string)

    field(:status, :string, default: "open")

    field(:author_id, :string)
    field(:opened_at, :utc_datetime_usec)
    field(:published_at, :utc_datetime_usec)
    field(:published_by, :string)

    field(:break_glass, :boolean, default: false)
    field(:break_glass_reason, :string)

    field(:test_run_id, :binary_id)

    timestamps()
  end

  @castable [
    :agent_id,
    :title,
    :description,
    :candidate_version_id,
    :base_version_id,
    :target_environment,
    :status,
    :author_id,
    :opened_at,
    :published_at,
    :published_by,
    :break_glass,
    :break_glass_reason,
    :test_run_id
  ]

  @doc false
  def changeset(change_request, attrs) do
    change_request
    |> cast(attrs, @castable)
    |> validate_required([:agent_id, :title, :candidate_version_id, :author_id, :status])
    |> validate_inclusion(:status, @statuses)
  end

  @doc "Whether this request is still in play."
  @spec open?(t()) :: boolean()
  def open?(%__MODULE__{status: status}), do: status in ["draft", "open", "approved"]

  def statuses, do: @statuses

  @type t :: %__MODULE__{}
end

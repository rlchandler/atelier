defmodule Atelier.Schema.ChangeRequest do
  @moduledoc """
  A proposal to move an agent, or a composition, from its live version to a candidate.

  The in-app pull request, and the only route to production. `status` is a
  summary of the event trail rather than the trail itself — the events are what
  actually happened, and this is the convenience index over them.

  `subject` says which kind of thing is proposed: an agent's request names
  the agent and two of its versions; a composition's names it and two of its
  versions. Everything else about a request — who opened it, who approved
  what hash, what blocks it — is the same for both, which is the point of
  one table.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(draft open approved published rejected withdrawn)

  schema "atelier_change_requests" do
    field(:subject, :string, default: "agent")
    field(:agent_id, :binary_id)
    field(:composition_id, :binary_id)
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
    :subject,
    :agent_id,
    :composition_id,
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
    |> validate_required([:subject, :title, :candidate_version_id, :author_id, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:subject, ~w(agent composition))
    |> validate_owner()
  end

  defp validate_owner(changeset) do
    case get_field(changeset, :subject) do
      "composition" -> validate_required(changeset, [:composition_id])
      _ -> validate_required(changeset, [:agent_id])
    end
  end

  @doc "What this request is about, as a subject."
  @spec subject(t()) :: Atelier.Subject.t()
  def subject(%__MODULE__{subject: "composition", composition_id: id}),
    do: Atelier.Subject.composition(id)

  def subject(%__MODULE__{agent_id: id}), do: Atelier.Subject.agent(id)

  @doc "Whether this request proposes a composition."
  @spec composition?(t()) :: boolean()
  def composition?(%__MODULE__{subject: "composition"}), do: true
  def composition?(_change_request), do: false

  @doc "Whether this request is still in play."
  @spec open?(t()) :: boolean()
  def open?(%__MODULE__{status: status}), do: status in ["draft", "open", "approved"]

  def statuses, do: @statuses

  @type t :: %__MODULE__{}
end

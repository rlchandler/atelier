defmodule Atelier.Schema.Run do
  @moduledoc """
  One execution of one definition against one input.

  **Append-only.** Editing a completed run forks a child (`parent_run_id`);
  re-running an unchanged definition appends a sibling. Nothing is overwritten,
  so the history is the table — including the branches that were tried and
  rejected, which are usually the most useful part of it.

  `definition_hash` is frozen onto the row rather than read through
  `version_id`, so a run stays readable and comparable after the version it came
  from has been superseded or retired.

  Ratings and notes are the only mutable fields, and they are review, not result.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(pending running completed error)

  schema "atelier_runs" do
    field(:agent_id, :binary_id)
    field(:version_id, :binary_id)
    field(:definition_hash, :string)
    field(:fixture_id, :binary_id)

    field(:seq, :integer)
    field(:label, :string)
    field(:parent_run_id, :binary_id)

    field(:request, :map, default: %{})
    field(:response, :map)
    field(:execution, :map)
    field(:mode, :string, default: "replay")

    field(:status, :string, default: "pending")
    field(:error, :string)
    field(:latency_ms, :integer)
    field(:token_usage, :map, default: %{})
    field(:estimated_cost, :float)

    field(:rating, :integer)
    field(:notes, :string)

    timestamps()
  end

  @castable [
    :agent_id,
    :version_id,
    :definition_hash,
    :fixture_id,
    :seq,
    :label,
    :parent_run_id,
    :request,
    :response,
    :execution,
    :mode,
    :status,
    :error,
    :latency_ms,
    :token_usage,
    :estimated_cost
  ]

  @doc false
  def changeset(run, attrs) do
    run
    |> cast(attrs, @castable)
    |> validate_required([:agent_id, :seq, :status, :request])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint([:agent_id, :seq])
  end

  @doc """
  Review-only changes.

  Deliberately separate from `changeset/2`, and deliberately unable to touch the
  request or the response: a review trail that can be edited into agreement with
  its conclusion is not a review trail.
  """
  def review_changeset(run, attrs) do
    run
    |> cast(attrs, [:rating, :notes, :label])
    |> validate_inclusion(:rating, 1..5)
  end

  @doc "The response's plain text, for comparison views."
  @spec response_text(t()) :: String.t()
  def response_text(%__MODULE__{response: %{"content" => content}}) when is_binary(content),
    do: content

  def response_text(_), do: ""

  def statuses, do: @statuses

  @type t :: %__MODULE__{}
end

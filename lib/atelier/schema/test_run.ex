defmodule Atelier.Schema.TestRun do
  @moduledoc """
  One execution of a suite against one definition.

  `required_failed` is separate from `failed` on purpose: it is the number the
  publish gate reads, and burying it inside a total would mean a gate that has to
  re-derive its own condition from a list.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  schema "atelier_test_runs" do
    field(:agent_id, :binary_id)
    field(:agent_version_id, :binary_id)
    field(:definition_hash, :string)
    field(:suite_revision_id, :binary_id)

    field(:started_at, :utc_datetime_usec)
    field(:finished_at, :utc_datetime_usec)

    field(:total, :integer, default: 0)
    field(:passed, :integer, default: 0)
    field(:failed, :integer, default: 0)
    field(:skipped, :integer, default: 0)
    field(:required_failed, :integer, default: 0)

    timestamps()
  end

  @doc false
  def changeset(run, attrs) do
    run
    |> cast(attrs, [
      :agent_id,
      :agent_version_id,
      :definition_hash,
      :suite_revision_id,
      :started_at,
      :finished_at,
      :total,
      :passed,
      :failed,
      :skipped,
      :required_failed
    ])

    # No `agent_id` requirement: a run of tool cases belongs to no agent, because
    # a tool is shared by several.
  end

  @doc "Whether this result permits a publish."
  @spec publishable?(t()) :: boolean()
  def publishable?(%__MODULE__{required_failed: 0}), do: true
  def publishable?(%__MODULE__{}), do: false

  @type t :: %__MODULE__{}
end

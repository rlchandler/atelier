defmodule Atelier.Schema.TestSuiteRevision do
  @moduledoc """
  Which cases existed when a suite ran.

  A published version records the revision it passed, so "what did we actually
  verify before shipping v7" stays answerable a year later — after cases have
  been added, edited, and retired. Without this, the answer decays into "whatever
  the suite contains today", which is not the same claim.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  schema "atelier_test_suite_revisions" do
    field(:subject, :string, default: "agent")
    field(:agent_id, :binary_id)
    field(:chain_id, :binary_id)
    field(:composition_id, :binary_id)
    field(:revision, :integer)
    field(:case_ids, {:array, :binary_id}, default: [])
    field(:content_hash, :string)

    timestamps()
  end

  @doc false
  def changeset(revision, attrs) do
    revision
    |> cast(attrs, [:subject, :agent_id, :chain_id, :revision, :case_ids])
    |> validate_required([:subject, :revision])
    |> validate_inclusion(:subject, ~w(agent chain))
    |> put_content_hash()
    |> unique_constraint([:agent_id, :revision])
    |> unique_constraint([:chain_id, :revision])
  end

  # Hashed over the sorted ids, so the same set of cases is the same revision
  # however it was assembled.
  defp put_content_hash(changeset) do
    ids = changeset |> get_field(:case_ids) |> Kernel.||([]) |> Enum.sort()
    put_change(changeset, :content_hash, Atelier.Definition.content_hash(%{"cases" => ids}))
  end

  @type t :: %__MODULE__{}
end

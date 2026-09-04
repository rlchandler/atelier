defmodule Atelier.Schema.ChainVersion do
  @moduledoc """
  One frozen arrangement of a chain: which agents, in what order, at which versions.

  Immutable once published, like every other version here. The steps carry a
  **pinned agent version** each, so a chain version names an exact combination
  rather than a set of moving parts — which is what makes it possible to answer
  "what did we actually ship" after something goes wrong.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(draft proposed published retired)

  schema "atelier_chain_versions" do
    field(:chain_id, :binary_id)
    field(:version, :integer)
    field(:status, :string, default: "draft")
    field(:steps, {:array, :map}, default: [])
    field(:content_hash, :string)
    field(:changelog, :string)
    field(:published_at, :utc_datetime_usec)
    field(:published_by, :string)

    timestamps()
  end

  @doc false
  def changeset(version, attrs) do
    version
    |> cast(attrs, [
      :chain_id,
      :version,
      :status,
      :steps,
      :changelog,
      :published_at,
      :published_by
    ])
    |> validate_required([:chain_id, :version, :status, :steps])
    |> validate_inclusion(:status, @statuses)
    |> validate_steps()
    |> put_content_hash()
    |> unique_constraint([:chain_id, :version])
  end

  # Positions are the chain's meaning, so they are checked rather than trusted:
  # a duplicate or a gap would make "step 3" ambiguous, and the run order is the
  # one thing a chain is for.
  defp validate_steps(changeset) do
    steps = get_field(changeset, :steps) || []
    positions = Enum.map(steps, &Map.get(&1, "position"))

    cond do
      steps == [] ->
        add_error(changeset, :steps, "a chain needs at least one step")

      Enum.any?(steps, &is_nil(Map.get(&1, "agent_key"))) ->
        add_error(changeset, :steps, "every step must name an agent")

      positions != Enum.to_list(1..length(steps)//1) ->
        add_error(changeset, :steps, "positions must run 1..n with no gaps or duplicates")

      true ->
        changeset
    end
  end

  defp put_content_hash(changeset) do
    steps = get_field(changeset, :steps) || []

    put_change(
      changeset,
      :content_hash,
      Atelier.Definition.content_hash(%{"steps" => steps})
    )
  end

  def statuses, do: @statuses

  @type t :: %__MODULE__{}
end

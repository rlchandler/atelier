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

  @handoffs ~w(accumulate last_message)
  @gates ~w(approval)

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

      problem = Enum.find_value(steps, &step_problem(&1, steps)) ->
        add_error(changeset, :steps, problem)

      true ->
        changeset
    end
  end

  # The keys the runner reads (`Atelier.Chains.Runner`). Checked at write time
  # because a chain is run by a worker nobody is watching: a `repair` naming a
  # step that does not exist should fail the publish, not the run.
  defp step_problem(step, steps) do
    names = Enum.map(steps, & &1["name"])

    cond do
      step["handoff"] not in [nil | @handoffs] ->
        "#{step["name"]}: handoff must be one of #{Enum.join(@handoffs, ", ")}"

      step["gate"] not in [nil | @gates] ->
        "#{step["name"]}: gate must be one of #{Enum.join(@gates, ", ")}"

      not (is_nil(step["verify"]) or is_binary(step["verify"])) ->
        "#{step["name"]}: verify must name a check"

      not (is_nil(step["context"]) or
               (is_list(step["context"]) and Enum.all?(step["context"], &is_binary/1))) ->
        "#{step["name"]}: context must be a list of variable names"

      true ->
        repair_problem(step, names)
    end
  end

  defp repair_problem(%{"repair" => repair} = step, names) when is_map(repair) do
    cond do
      not (is_nil(repair["max"]) or (is_integer(repair["max"]) and repair["max"] >= 0)) ->
        "#{step["name"]}: repair max must be a whole number"

      not (is_nil(repair["step"]) or repair["step"] in names) ->
        "#{step["name"]}: repair names a step this chain does not have"

      true ->
        nil
    end
  end

  defp repair_problem(%{"repair" => nil}, _names), do: nil
  defp repair_problem(%{"repair" => _}, _names), do: "repair must be a map"
  defp repair_problem(_step, _names), do: nil

  @doc "The hand-off strategies a step may declare."
  def handoffs, do: @handoffs

  @doc "The gates a step may declare."
  def gates, do: @gates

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

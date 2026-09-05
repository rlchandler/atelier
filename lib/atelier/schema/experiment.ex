defmodule Atelier.Schema.Experiment do
  @moduledoc """
  A named grouping over runs: one agent, one frozen input, and everything
  tried against it.

  An experiment holds nothing a run does not. The baseline — the request and
  response copied out of a production trace — is itself a run
  (`baseline_run_id`), so it compares to every variant the way any two runs
  compare, and the fork tree, the samples, the ratings and the notes are the
  runs' own. What the experiment adds is the question: a title, a hypothesis,
  and eventually a chosen answer.

  `origin` records where it came from: `trace` for one seeded from a captured
  interaction, `blank` for a prompt tried before it existed anywhere, `import`
  for one loaded from another node's export.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(open resolved abandoned)
  @origins ~w(trace blank import)

  schema "atelier_experiments" do
    field(:agent_id, :binary_id)
    field(:fixture_id, :binary_id)

    field(:title, :string)
    field(:hypothesis, :string)
    field(:status, :string, default: "open")
    field(:origin, :string, default: "trace")
    field(:source, :map, default: %{})

    field(:baseline_run_id, :binary_id)
    field(:chosen_run_id, :binary_id)
    field(:created_by, :string)
    field(:imported_from, :map)

    timestamps()
  end

  @castable [
    :agent_id,
    :fixture_id,
    :title,
    :hypothesis,
    :status,
    :origin,
    :source,
    :baseline_run_id,
    :chosen_run_id,
    :created_by,
    :imported_from
  ]

  @doc false
  def changeset(experiment, attrs) do
    experiment
    |> cast(attrs, @castable)
    |> validate_required([:agent_id, :title, :status, :origin])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:origin, @origins)
  end

  @doc "Title, hypothesis, status, and the chosen run: what a person edits."
  def review_changeset(experiment, attrs) do
    experiment
    |> cast(attrs, [:title, :hypothesis, :status, :chosen_run_id])
    |> validate_required([:title, :status])
    |> validate_inclusion(:status, @statuses)
  end

  def statuses, do: @statuses
  def origins, do: @origins

  @type t :: %__MODULE__{}
end

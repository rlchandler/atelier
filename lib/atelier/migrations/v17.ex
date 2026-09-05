defmodule Atelier.Migrations.V17 do
  @moduledoc """
  Experiments: a named grouping over runs.

  An experiment is an agent, one frozen input (a fixture), and the runs made
  while iterating on it — the baseline captured from production, every
  variant tried, every sample of each. Nothing here holds a request or a
  response of its own: those are runs, and a run that belongs to an
  experiment says so in `atelier_runs.experiment_id`. Deleting the experiment
  leaves the runs where they were, unlabelled, because a run is evidence and
  the grouping is a note about it.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:atelier_experiments, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(
        :fixture_id,
        references(:atelier_fixtures, type: :binary_id, on_delete: :nilify_all, prefix: prefix)
      )

      add(:title, :string, null: false)
      add(:hypothesis, :text)
      add(:status, :string, null: false, default: "open")
      add(:origin, :string, null: false, default: "trace")
      # Where it came from: the trace and event a baseline was copied out of.
      add(:source, :map, null: false, default: %{})
      add(:baseline_run_id, :binary_id)
      add(:chosen_run_id, :binary_id)
      add(:created_by, :string)
      add(:imported_from, :map)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_experiments, [:agent_id, :inserted_at], prefix: prefix))
    create(index(:atelier_experiments, [:status], prefix: prefix))

    alter table(:atelier_runs, prefix: prefix) do
      add(
        :experiment_id,
        references(:atelier_experiments,
          type: :binary_id,
          on_delete: :nilify_all,
          prefix: prefix
        )
      )
    end

    create(
      index(:atelier_runs, [:experiment_id], where: "experiment_id IS NOT NULL", prefix: prefix)
    )
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:atelier_runs, prefix: prefix) do
      remove(:experiment_id)
    end

    drop_if_exists(table(:atelier_experiments, prefix: prefix))
  end
end

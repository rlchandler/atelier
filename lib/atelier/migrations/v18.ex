defmodule Atelier.Migrations.V18 do
  @moduledoc """
  Experiments go.

  They were a second way to edit a prompt and a second way to read runs, on
  a model that already had one of each: a fixture groups its runs, the draft
  editor runs a working copy, and a run compares to any other. The table and
  the column come out; the runs that belonged to an experiment stay as runs.
  A run's target used to be able to say `experiment`; it now says `working`
  with the definition hash it always carried, which is what it was.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)
    table_name = if prefix, do: "#{prefix}.atelier_runs", else: "atelier_runs"

    execute("""
    UPDATE #{table_name}
    SET target_kind = 'working', target_ref = definition_hash
    WHERE target_kind = 'experiment'
    """)

    alter table(:atelier_runs, prefix: prefix) do
      remove(:experiment_id)
    end

    drop_if_exists(table(:atelier_experiments, prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:atelier_experiments, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:agent_id, :binary_id, null: false)
      add(:fixture_id, :binary_id)
      add(:title, :string, null: false)
      add(:hypothesis, :text)
      add(:status, :string, null: false, default: "open")
      add(:origin, :string, null: false, default: "trace")
      add(:source, :map, null: false, default: %{})
      add(:baseline_run_id, :binary_id)
      add(:chosen_run_id, :binary_id)
      add(:created_by, :string)
      add(:imported_from, :map)
      timestamps(type: :utc_datetime_usec)
    end

    alter table(:atelier_runs, prefix: prefix) do
      add(:experiment_id, :binary_id)
    end
  end
end

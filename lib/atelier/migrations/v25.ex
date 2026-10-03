defmodule Atelier.Migrations.V25 do
  @moduledoc """
  What running agents somewhere other than this database needs.

  A runner in a sandbox reaches this database through the runner API
  (`Atelier.Store`), and three things that were safe in one BEAM are not once
  the writer is across a network:

    * **Two drivers on one run.** The composition run's `execution` map is
      written read-modify-write. `lock_version` makes a stale write an error the
      engine can retry, instead of a silent loss of whatever the other driver
      wrote.
    * **Who wrote it.** `runner` records the name of the runner key a run or a
      test run arrived under, so a record says where it was executed.
    * **Files a tool wrote.** The builder's screens cannot read a sandbox's
      disk, so the runner uploads them: `atelier_files` is the index, and
      `atelier_blobs` holds the bytes for the default `Atelier.Blobs.Database`.
      A host with object storage keeps the index here and the bytes there.

  Internal. The public API is `Atelier.migrate/1`.
  """

  use Ecto.Migration

  def up(opts \\ []) do
    prefix = opts[:prefix]

    alter table(:atelier_runs, prefix: prefix) do
      add(:lock_version, :integer, null: false, default: 1)
      add(:runner, :string)
    end

    alter table(:atelier_test_runs, prefix: prefix) do
      add(:runner, :string)
    end

    create table(:atelier_files, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:trace_id, :binary_id)
      add(:run_id, :binary_id)
      add(:path, :text, null: false)
      add(:sha256, :string, null: false)
      add(:size, :integer, null: false)
      add(:content_type, :string)
      add(:blob_ref, :text, null: false)
      add(:runner, :string)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # The same bytes uploaded twice — a retried request — are one row.
    create(unique_index(:atelier_files, [:trace_id, :path, :sha256], prefix: prefix))
    create(index(:atelier_files, [:run_id], prefix: prefix))

    create table(:atelier_blobs, primary_key: false, prefix: prefix) do
      add(:key, :text, primary_key: true)
      add(:content, :binary, null: false)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    :ok
  end

  def down(opts \\ []) do
    prefix = opts[:prefix]

    drop_if_exists(table(:atelier_blobs, prefix: prefix))
    drop_if_exists(table(:atelier_files, prefix: prefix))

    alter table(:atelier_test_runs, prefix: prefix) do
      remove(:runner)
    end

    alter table(:atelier_runs, prefix: prefix) do
      remove(:runner)
      remove(:lock_version)
    end

    :ok
  end
end

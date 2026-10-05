defmodule Atelier.Migrations.V26 do
  @moduledoc """
  Where the applied schema version is recorded: a one-row table,
  `atelier_schema`, on every database.

  Versions up to 25 recorded it as a comment on `atelier_agent_versions` —
  Postgres has table comments and SQLite does not, and one mechanism on both
  beats a different one per database. `Atelier.Migration` records the version in
  this table from here on; until it exists, a Postgres database is read the old
  way, which is how an upgrade from v25 finds where it starts.

  On SQLite the table may already exist — a SQLite database records every
  version here, from the first — so it is created only if missing, and left in
  place on the way down.

  Internal. The public API is `Atelier.migrate/1`.
  """

  use Ecto.Migration

  def up(opts \\ []) do
    create_if_not_exists table(:atelier_schema, primary_key: false, prefix: opts[:prefix]) do
      add(:version, :integer, null: false)
    end

    :ok
  end

  def down(opts \\ []) do
    if Atelier.Dialect.for(repo()) == Atelier.Dialect.Postgres do
      drop_if_exists(table(:atelier_schema, prefix: opts[:prefix]))
    end

    :ok
  end
end

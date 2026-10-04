defmodule Atelier.MigrationV26Test do
  @moduledoc """
  v26 moves where the applied version is recorded, from a comment on a table
  (Postgres only) to `atelier_schema` (both databases). The upgrade has to find
  where it starts from the old record, and the way back has to leave the old
  record behind — on Postgres, a comment the builds before v26 can read.
  """

  use Atelier.Test.DataCase, async: false

  defmodule DownTo25 do
    use Ecto.Migration
    def up, do: Atelier.Migration.down(version: 25)
    def down, do: :ok
  end

  defmodule UpTo26 do
    use Ecto.Migration
    def up, do: Atelier.Migration.up(version: 26)
    def down, do: :ok
  end

  defp migrate(version, module),
    do: Ecto.Migrator.up(Atelier.TestRepo, version, module, log: false)

  defp schema_table?,
    do:
      Atelier.Dialect.for(Atelier.TestRepo).table_exists?(Atelier.TestRepo, "atelier_schema", [])

  test "from v25 and back again, the version is always where the build looks for it" do
    assert Atelier.migrated_version() == 26
    assert schema_table?()

    migrate(99_991_231_000_001, DownTo25)
    assert Atelier.migrated_version() == 25

    case Atelier.Dialect.for(Atelier.TestRepo) do
      # Below v26 a Postgres database is what an older build left: no table, and
      # the version in the comment.
      Atelier.Dialect.Postgres ->
        refute schema_table?()
        assert Atelier.Dialect.Postgres.legacy_version(Atelier.TestRepo, []) == 25

      # A SQLite database has nowhere else to record it.
      Atelier.Dialect.SQLite ->
        assert schema_table?()
    end

    migrate(99_991_231_000_002, UpTo26)
    assert Atelier.migrated_version() == 26
    assert schema_table?()
  end
end

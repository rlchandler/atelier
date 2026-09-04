defmodule Atelier.Migrations.V14 do
  @moduledoc """
  The library's tables take the library's name.

  Everything created through version 13 was prefixed `agent_builder_`. This
  renames every table, index, and constraint under that prefix to `atelier_`,
  discovered from the catalog rather than listed here, so an object added by an
  earlier version and forgotten in a hand-written list cannot be left behind
  with the old name — which is how a `unique_constraint/2` that names the new
  index stops matching the error Postgres raises.

  Constraints go first because renaming a primary-key or unique constraint
  renames its index with it; the index pass then picks up the plain indexes.
  Down renames everything back, so a deployment that has to roll to a build
  that still says `agent_builder_` finds its tables where it expects them.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @old "agent_builder_"
  @new "atelier_"

  @doc false
  def up(opts \\ []), do: rename_all(Keyword.get(opts, :prefix) || "public", @old, @new)

  @doc false
  def down(opts \\ []), do: rename_all(Keyword.get(opts, :prefix) || "public", @new, @old)

  defp rename_all(schema, from, to) do
    execute("""
    DO $$
    DECLARE
      r record;
      skip integer := #{String.length(from) + 1};
    BEGIN
      FOR r IN
        SELECT c.conname AS name, c.conrelid::regclass AS rel
        FROM pg_constraint c
        JOIN pg_namespace n ON n.oid = c.connamespace
        WHERE n.nspname = '#{schema}' AND c.conname LIKE '#{like(from)}%'
      LOOP
        EXECUTE format('ALTER TABLE %s RENAME CONSTRAINT %I TO %I',
                       r.rel, r.name, '#{to}' || substr(r.name, skip));
      END LOOP;

      FOR r IN
        SELECT indexname AS name FROM pg_indexes
        WHERE schemaname = '#{schema}' AND indexname LIKE '#{like(from)}%'
      LOOP
        EXECUTE format('ALTER INDEX %I.%I RENAME TO %I',
                       '#{schema}', r.name, '#{to}' || substr(r.name, skip));
      END LOOP;

      FOR r IN
        SELECT tablename AS name FROM pg_tables
        WHERE schemaname = '#{schema}' AND tablename LIKE '#{like(from)}%'
      LOOP
        EXECUTE format('ALTER TABLE %I.%I RENAME TO %I',
                       '#{schema}', r.name, '#{to}' || substr(r.name, skip));
      END LOOP;
    END $$;
    """)
  end

  # `_` is a LIKE wildcard; the prefix has to match itself literally.
  defp like(prefix), do: String.replace(prefix, "_", "\\_")
end

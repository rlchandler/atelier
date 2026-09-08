defmodule Atelier.Migration do
  @moduledoc """
  The library's schema, migrated by the host.

  A host adds one small migration that delegates here:

      defmodule MyApp.Repo.Migrations.AddAtelier do
        use Ecto.Migration

        def up, do: Atelier.Migration.up(version: 1)
        def down, do: Atelier.Migration.down(version: 1)
      end

  Deliberately not a generator that copies migration files into the host. A
  generator hands ownership of the DDL to the consumer, which means every
  upgrade is "re-run the scaffold and hope the diff is clean". This way the
  library owns its own tables, and moving to a later schema version is one more
  three-line migration.

  `up/1` is idempotent with respect to versions already applied: it reads the
  recorded version and applies only the steps above it, so calling it twice is
  harmless.

  Tables are prefixed `atelier_` because a host is entitled to have its own
  `agents` table and should not have to care that we wanted the name. They were
  `agent_builder_` through version 13; version 14 renames them, and the version
  bookkeeping below reads whichever name the database currently has.
  """

  use Ecto.Migration

  @initial_version 1
  @current_version 21

  @doc "Migrate up to `:version` (defaults to the newest this build knows)."
  @spec up(keyword()) :: :ok
  def up(opts \\ []) do
    target = Keyword.get(opts, :version, @current_version)
    applied = migrated_version(opts)

    if applied < target do
      change(applied + 1, target, :up, opts)
    end

    :ok
  end

  @doc "Migrate down to `:version` (defaults to removing everything)."
  @spec down(keyword()) :: :ok
  def down(opts \\ []) do
    target = Keyword.get(opts, :version, @initial_version - 1)
    applied = migrated_version(opts)

    if applied > target do
      change(applied, target + 1, :down, opts)
    end

    :ok
  end

  @doc """
  Declared correlation fields the traces table has no column for.

  A host that adds a field to its declaration after version 16 ran needs a
  migration of its own for the column; this is how it finds out which.
  """
  @spec correlation_diff(keyword()) :: [atom()]
  def correlation_diff(opts \\ []) do
    prefix = Keyword.get(opts, :prefix, "public")
    repo = Keyword.get_lazy(opts, :repo, &migration_or_configured_repo/0)

    query = """
    SELECT column_name FROM information_schema.columns
    WHERE table_schema = '#{prefix}' AND table_name = 'atelier_traces'
    """

    case repo.query(query, [], log: false) do
      {:ok, %{rows: rows}} ->
        present = Enum.map(rows, fn [name] -> name end)
        Atelier.Correlation.names() |> Enum.reject(&(to_string(&1) in present))

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc "The newest schema version this build of the library knows about."
  @spec current_version() :: pos_integer()
  def current_version, do: @current_version

  @doc """
  The schema version currently applied.

  Recorded as a comment on the versions table rather than in a table of our own:
  one fewer object to create, and it cannot drift out of sync with the thing it
  describes because it is attached to it.
  """
  @spec migrated_version(keyword()) :: non_neg_integer()
  def migrated_version(opts \\ []) do
    prefix = Keyword.get(opts, :prefix, "public")
    repo = Keyword.get_lazy(opts, :repo, &migration_or_configured_repo/0)

    # `to_regclass`, never `::regclass` — the cast raises when the table does not
    # exist, and raising inside a migration's transaction aborts it, so the very
    # first `up/1` on a fresh database would fail on the check meant to make it
    # safe. `to_regclass` returns NULL instead, and `obj_description(NULL, ...)`
    # is NULL, which is exactly "no version applied yet".
    query = """
    SELECT COALESCE(
      obj_description(to_regclass('#{prefix}.atelier_agent_versions'), 'pg_class'),
      obj_description(to_regclass('#{prefix}.agent_builder_agent_versions'), 'pg_class')
    )
    """

    case repo.query(query, [], log: false) do
      {:ok, %{rows: [[version]]}} when is_binary(version) -> String.to_integer(version)
      _ -> 0
    end
  rescue
    _ -> 0
  end

  defp change(from, to, direction, opts) do
    steps =
      case direction do
        :up -> Enum.to_list(from..to)
        :down -> from..to |> Enum.to_list()
      end

    for step <- steps do
      apply(module_for(step), direction, [opts])
    end

    record_version(direction, to, opts)
  end

  defp record_version(:up, version, opts), do: do_record_version(version, opts)
  defp record_version(:down, version, opts), do: do_record_version(version - 1, opts)

  defp do_record_version(version, opts) do
    prefix = Keyword.get(opts, :prefix, "public")

    if version >= @initial_version do
      execute(
        "COMMENT ON TABLE #{prefix}.#{versions_table(version)} IS '#{version}'",
        ""
      )
    end
  end

  # The rename happens in version 14, so the table carrying the comment has the
  # old name below it and the new name from it on — in both directions.
  @rename_version 14
  defp versions_table(version) when version >= @rename_version, do: "atelier_agent_versions"
  defp versions_table(_version), do: "agent_builder_agent_versions"

  defp module_for(1), do: Atelier.Migrations.V1
  defp module_for(2), do: Atelier.Migrations.V2
  defp module_for(3), do: Atelier.Migrations.V3
  defp module_for(4), do: Atelier.Migrations.V4
  defp module_for(5), do: Atelier.Migrations.V5
  defp module_for(6), do: Atelier.Migrations.V6
  defp module_for(7), do: Atelier.Migrations.V7
  defp module_for(8), do: Atelier.Migrations.V8
  defp module_for(9), do: Atelier.Migrations.V9
  defp module_for(10), do: Atelier.Migrations.V10
  defp module_for(11), do: Atelier.Migrations.V11
  defp module_for(12), do: Atelier.Migrations.V12
  defp module_for(13), do: Atelier.Migrations.V13
  defp module_for(14), do: Atelier.Migrations.V14
  defp module_for(15), do: Atelier.Migrations.V15
  defp module_for(16), do: Atelier.Migrations.V16
  defp module_for(17), do: Atelier.Migrations.V17
  defp module_for(18), do: Atelier.Migrations.V18
  defp module_for(19), do: Atelier.Migrations.V19
  defp module_for(20), do: Atelier.Migrations.V20
  defp module_for(21), do: Atelier.Migrations.V21

  # Inside a migration the runner owns the repo; outside one — an ops check, a
  # health endpoint, a test asserting the schema is current — there is no runner,
  # so fall back to the configured repo rather than raising. Reading the applied
  # version should not require being mid-migration.
  defp migration_or_configured_repo do
    repo()
  rescue
    _ -> Atelier.Config.repo!()
  end
end

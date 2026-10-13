defmodule Atelier.Dialect.SQLite do
  @moduledoc """
  `Atelier.Dialect` for SQLite, through `ecto_sqlite3`.

  SQLite allows one writer at a time. That is what keeps a composition's claims
  correct without a row lock — a transaction begun `IMMEDIATE` holds the write
  lock from its first statement, so two claims cannot interleave — and it is why
  `check!/1` refuses to start on a Repo that begins transactions any other way.
  It is also why SQLite hosts are promised one driver per run: several would be
  correct, with their writes taking turns, but that is not what is tested here.

  The Repo this expects:

      config :my_app, MyApp.Repo,
        database: "priv/my_app.db",
        journal_mode: :wal,
        busy_timeout: 5_000,
        default_transaction_mode: :immediate,
        after_connect: {Atelier, :sqlite_after_connect, []}

  `after_connect/1` makes a new, empty database one with
  `auto_vacuum = INCREMENTAL`, and leaves any other alone. Neither of the
  Repo's own ways does that: `exqlite`'s `:auto_vacuum` is applied after the
  switch to WAL has written to the file, too late for SQLite to take it, and
  `custom_pragmas` sets it on every connection, which writes even when the
  database has it already. A write from a connection opening while another is
  in a transaction that has read makes that transaction's next write fail at
  once with "Database busy"; under a test sandbox, that is a test failing.

  See `docs/sqlite.md`.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Dialect

  require Logger

  @minimum {3, 35, 0}

  @impl true
  def placeholder(n), do: "?#{n}"

  # No array parameters: one placeholder per value.
  @impl true
  def in_list(column, [], _first), do: {"#{column} IN (NULL)", []}

  def in_list(column, values, first) do
    marks = values |> Enum.with_index(first) |> Enum.map_join(", ", fn {_, n} -> "?#{n}" end)
    {"#{column} IN (#{marks})", values}
  end

  # `ecto_sqlite3` stores a binary_id as its text form by default.
  @impl true
  def dump_id(uuid), do: uuid

  @impl true
  def load_id(value), do: value

  # What `ecto_sqlite3` would have written for the same field, so a row the
  # bundle writer inserts reads back through a schema like any other: JSON text
  # for a map or a list, ISO 8601 for a timestamp.
  @impl true
  def dump_value(%DateTime{} = at), do: DateTime.to_iso8601(at)
  def dump_value(%NaiveDateTime{} = at), do: NaiveDateTime.to_iso8601(at)
  def dump_value(value) when is_map(value) or is_list(value), do: Jason.encode!(value)
  def dump_value(value) when is_boolean(value), do: if(value, do: 1, else: 0)
  def dump_value(value), do: value

  @impl true
  def json_default(term), do: {:fragment, "'#{Jason.encode!(term)}'"}

  @impl true
  def table_exists?(repo, table, _opts) do
    case repo.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1", [table],
           log: false
         ) do
      {:ok, %{rows: [_ | _]}} -> true
      _ -> false
    end
  end

  @impl true
  def columns(repo, table, _opts) do
    case repo.query("SELECT name FROM pragma_table_info(?1)", [table], log: false) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [name] -> name end)}
      {:error, reason} -> {:error, reason}
    end
  end

  # A SQLite database only ever recorded its version in `atelier_schema`.
  @impl true
  def legacy_version(_repo, _opts), do: nil

  @impl true
  def record_legacy_version(_version, _opts), do: :ok

  # The single writer is the lock — see the moduledoc.
  @impl true
  def claim_lock(query), do: query

  @impl true
  def prefix!(opts) do
    case Keyword.get(opts, :prefix) do
      nil ->
        nil

      prefix ->
        raise ArgumentError,
              "Atelier cannot put its tables under prefix #{inspect(prefix)} on SQLite: " <>
                "SQLite has no schemas, and an attached database is a separate file whose " <>
                "transactions do not span the main one. Leave :prefix out; the tables are " <>
                "named atelier_* in your database"
    end
  end

  @impl true
  def check!(repo) do
    config = repo.config()

    unless config[:default_transaction_mode] == :immediate do
      raise ArgumentError, """
      Atelier needs #{inspect(repo)} to begin transactions IMMEDIATE on SQLite.

      Without it, two composition claims can both read before either writes,
      and one fails with SQLITE_BUSY instead of being told the node is taken.
      Add to the Repo's config:

          config :your_app, #{inspect(repo)}, default_transaction_mode: :immediate
      """
    end

    check_version!(repo)

    unless config[:journal_mode] == :wal,
      do: warn(repo, "journal_mode: :wal", "readers block the writer without it")

    unless (config[:busy_timeout] || 0) >= 1_000,
      do:
        warn(
          repo,
          "busy_timeout: 5_000",
          "a write that finds the database busy fails instead of waiting"
        )

    # What the database is, not what the config asked for: the setting only
    # takes on a new database, so a Repo can ask for it and not have it.
    unless incremental_vacuum?(repo),
      do:
        warn(
          repo,
          "after_connect: {Atelier, :sqlite_after_connect, []}",
          "pruned traces will not free disk space (on an existing database, " <>
            "run PRAGMA auto_vacuum = INCREMENTAL then VACUUM once)"
        )

    :ok
  end

  @doc """
  A connection's `after_connect`: a new, empty database becomes one with
  `auto_vacuum = INCREMENTAL`. Nothing is written on any other.
  """
  def after_connect(conn) do
    query = &apply(connection(), :query, [conn, &1, [], []])

    with {:ok, %{rows: [[mode]]}} when mode != 2 <- query.("PRAGMA auto_vacuum"),
         {:ok, %{rows: [[0]]}} <- query.("SELECT count(*) FROM sqlite_master") do
      {:ok, _} = query.("PRAGMA auto_vacuum = INCREMENTAL")
      {:ok, _} = query.("VACUUM")
    end

    :ok
  end

  # ecto_sqlite3 is the host's dependency, not Atelier's.
  defp connection, do: Module.concat([Ecto, Adapters, SQLite3, Connection])

  defp incremental_vacuum?(repo) do
    case repo.query("PRAGMA auto_vacuum", [], log: false) do
      {:ok, %{rows: [[2]]}} -> true
      {:ok, _} -> false
      # A Repo not up yet cannot be asked; say nothing rather than guess.
      _ -> true
    end
  rescue
    _ -> true
  end

  defp check_version!(repo) do
    case repo.query("SELECT sqlite_version()", [], log: false) do
      {:ok, %{rows: [[version]]}} ->
        if parse(version) < @minimum do
          raise ArgumentError,
                "Atelier needs SQLite 3.35 or newer; #{inspect(repo)} is on #{version}"
        end

      _ ->
        :ok
    end
  rescue
    error in ArgumentError -> reraise error, __STACKTRACE__
    # A Repo not up yet: the version is asked again on nothing, and the first
    # query that needs a newer SQLite will say so itself.
    _ -> :ok
  end

  defp parse(version) do
    case version |> String.split(".") |> Enum.map(&Integer.parse/1) do
      [{a, _}, {b, _}, {c, _} | _] -> {a, b, c}
      [{a, _}, {b, _}] -> {a, b, 0}
      _ -> {0, 0, 0}
    end
  end

  defp warn(repo, setting, why) do
    Logger.warning("[atelier] #{inspect(repo)} on SQLite: set #{setting} — #{why}")
  end

  # Returns the pages pruning freed, on a database created with
  # `auto_vacuum = INCREMENTAL`; on any other, there is nothing it can do.
  @impl true
  def after_prune(repo) do
    case repo.query("PRAGMA auto_vacuum", [], log: false) do
      {:ok, %{rows: [[2]]}} -> repo.query("PRAGMA incremental_vacuum", [], log: false)
      _ -> :ok
    end

    :ok
  rescue
    _ -> :ok
  end
end

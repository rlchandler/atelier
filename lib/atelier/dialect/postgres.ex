defmodule Atelier.Dialect.Postgres do
  @moduledoc """
  `Atelier.Dialect` for Postgres: the reference database.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Dialect

  import Ecto.Query, only: [lock: 2]

  @impl true
  def placeholder(n), do: "$#{n}"

  @impl true
  def in_list(column, values, first), do: {"#{column} = ANY($#{first})", [values]}

  @impl true
  def dump_id(uuid), do: Ecto.UUID.dump!(uuid)

  @impl true
  def load_id(value), do: Ecto.UUID.load!(value)

  # Postgrex takes a map or list for a jsonb column, and a DateTime as it is.
  @impl true
  def dump_value(value), do: value

  @impl true
  def json_default(term), do: {:fragment, "'#{Jason.encode!(term)}'::jsonb"}

  @impl true
  def table_exists?(repo, table, opts) do
    case repo.query("SELECT to_regclass($1) IS NOT NULL", [qualified(table, opts)], log: false) do
      {:ok, %{rows: [[exists]]}} -> exists == true
      _ -> false
    end
  end

  @impl true
  def columns(repo, table, opts) do
    sql = """
    SELECT column_name FROM information_schema.columns
    WHERE table_schema = $1 AND table_name = $2
    """

    case repo.query(sql, [Keyword.get(opts, :prefix) || "public", table], log: false) do
      {:ok, %{rows: rows}} -> {:ok, Enum.map(rows, fn [name] -> name end)}
      {:error, reason} -> {:error, reason}
    end
  end

  # Versions up to 25 were recorded as a comment on `atelier_agent_versions`.
  # `to_regclass`, never `::regclass` — the cast raises when the table does not
  # exist, and raising inside a migration's transaction aborts it.
  @impl true
  def legacy_version(repo, opts) do
    sql = "SELECT obj_description(to_regclass($1), 'pg_class')"

    case repo.query(sql, [qualified("atelier_agent_versions", opts)], log: false) do
      {:ok, %{rows: [[version]]}} when is_binary(version) -> String.to_integer(version)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @impl true
  def record_legacy_version(version, opts) when version >= 1 do
    Ecto.Migration.execute(
      "COMMENT ON TABLE #{qualified("atelier_agent_versions", opts)} IS '#{version}'",
      ""
    )

    :ok
  end

  def record_legacy_version(_version, _opts), do: :ok

  @impl true
  def claim_lock(query), do: lock(query, "FOR UPDATE")

  @impl true
  def prefix!(opts), do: Keyword.get(opts, :prefix)

  @impl true
  def check!(_repo), do: :ok

  # Postgres's autovacuum returns the space; nothing to do.
  @impl true
  def after_prune(_repo), do: :ok

  defp qualified(table, opts), do: "#{Keyword.get(opts, :prefix) || "public"}.#{table}"
end

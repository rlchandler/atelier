defmodule Atelier.Dialect do
  @moduledoc """
  Everything about Atelier's SQL that depends on which database it is.

  Almost all of Atelier goes through Ecto and does not care. What does care is
  collected here, behind one behaviour with two implementations —
  `Atelier.Dialect.Postgres` and `Atelier.Dialect.SQLite` — chosen from the
  configured Repo's adapter. A host that changes its Repo changes Atelier;
  there is no setting of Atelier's own.

  What differs:

    * the raw SQL the bundle writer and the migrations run — placeholders, a
      list parameter, how an id and a map are passed;
    * finding out what a table has, and whether it exists;
    * the default of a JSON column in a migration;
    * whether a claim takes a row lock (`claim_lock/1`) or relies on SQLite's
      single writer;
    * what `:prefix` means;
    * what to check at boot, and what to do after pruning.

  Internal. The public API is `Atelier`.
  """

  @typedoc "One of the two implementations."
  @type t :: module()

  @doc "A positional parameter in raw SQL: `$1`, or `?1`."
  @callback placeholder(pos_integer()) :: String.t()

  @doc """
  `column IN (the values)` in raw SQL, its parameters numbered from `first`.
  Answers the clause and the parameters it takes.
  """
  @callback in_list(column :: String.t(), values :: [term()], first :: pos_integer()) ::
              {String.t(), [term()]}

  @doc "A uuid as the driver wants it for a raw query."
  @callback dump_id(String.t()) :: term()

  @doc "A uuid read back from a raw query."
  @callback load_id(term()) :: String.t()

  @doc "Any other value as the driver wants it for a raw query."
  @callback dump_value(term()) :: term()

  @doc "A migration default for a JSON column holding `term`."
  @callback json_default(term()) :: term()

  @doc "Whether `table` exists."
  @callback table_exists?(repo :: module(), table :: String.t(), opts :: keyword()) :: boolean()

  @doc "The columns `table` has."
  @callback columns(repo :: module(), table :: String.t(), opts :: keyword()) ::
              {:ok, [String.t()]} | {:error, term()}

  @doc """
  The migration version a database recorded before `atelier_schema` existed,
  or nil. Only Postgres had one; it goes with the first Hex release.
  """
  @callback legacy_version(repo :: module(), opts :: keyword()) :: non_neg_integer() | nil

  @doc "Record a version below the one that created `atelier_schema` (a down past it)."
  @callback record_legacy_version(non_neg_integer(), opts :: keyword()) :: :ok

  @doc "`query` holding the row it reads until the transaction ends, where the database can."
  @callback claim_lock(Ecto.Query.t()) :: Ecto.Query.t()

  @doc "The prefix `opts` asks for, or a refusal where the database has no such thing."
  @callback prefix!(opts :: keyword()) :: String.t() | nil

  @doc "Refuse a Repo configured in a way Atelier cannot be correct on. Warn on the rest."
  @callback check!(repo :: module()) :: :ok

  @doc "What to do after traces were pruned."
  @callback after_prune(repo :: module()) :: :ok

  @doc "The dialect of `repo`."
  @spec for(module()) :: t()
  def for(repo) do
    if Code.ensure_loaded?(repo) and function_exported?(repo, :__adapter__, 0) and
         repo.__adapter__() == Ecto.Adapters.SQLite3,
       do: Atelier.Dialect.SQLite,
       else: Atelier.Dialect.Postgres
  end

  @doc "The dialect of the configured Repo."
  @spec current() :: t()
  def current, do: __MODULE__.for(Atelier.Config.repo!())

  @doc """
  Rewrite `$n` placeholders for `dialect`. Raw SQL in this library is written
  with Postgres placeholders and passed through here, so it is written once.
  """
  @spec sql(t(), String.t()) :: String.t()
  def sql(dialect, sql) do
    Regex.replace(~r/\$(\d+)/, sql, fn _, n -> dialect.placeholder(String.to_integer(n)) end)
  end
end

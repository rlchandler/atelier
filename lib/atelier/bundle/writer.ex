defmodule Atelier.Bundle.Writer do
  @moduledoc """
  Writing a bundle into a database, in SQL.

  SQL rather than the library's own schemas, because this runs from migrations
  as well as from a running application. A schema struct describes the tables as
  they are in the build you are running, not as they were at the point in the
  migration sequence where an import sits — add a column later and a fresh
  database replaying its migrations reaches the import with a struct expecting a
  column that is not there yet. That is the ordinary way a data migration rots,
  and writing columns explicitly is what avoids it.

  ## What it will not do

  It never publishes over a live version. An agent the database already has is
  skipped, or its incoming definition is landed as a **draft** for somebody to
  review — the same restraint `Atelier.Transfer` applies to anything arriving
  over the network. Restoring a backup must not quietly rewrite what production
  is running.

  Replacing an *open* draft is allowed under `:draft` and reported separately,
  because a person may have had work open. What it replaces is not destroyed:
  a draft becomes a new version row and the previous one stays in the agent's
  history, so their edit is recoverable rather than gone.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Bundle
  alias Atelier.Definition

  @type result :: %{
          written: [String.t()],
          skipped: [String.t()],
          drafted: [String.t()],
          replaced: [String.t()]
        }

  @doc """
  Write every section a decoded bundle carries.

  Options:

    * `:on_conflict` — `:skip` (default) leaves what is already there alone;
      `:draft` lands a differing definition as a draft on the existing agent,
      opening one or replacing the one already open.
    * `:prefix` — the schema prefix, for a host that namespaces its tables.
    * `:origin` — what an agent records about where it came from, `"imported"`
      unless the caller says otherwise.
  """
  @spec write(module(), map(), keyword()) :: {:ok, result()} | {:error, term()}
  def write(repo, bundle, opts \\ []) do
    with {:ok, bundle} <- Bundle.decode(bundle) do
      # One transaction over every section. An import is one act from the
      # caller's side — `mix atelier.import`, a transfer landing, a migration
      # seeding — and a bundle that wrote its agents and then failed on its test
      # cases leaves a database no retry can reconcile, because the retry finds
      # the agents already there and skips them.
      #
      # A migration is already in a transaction; Postgres makes this a savepoint
      # inside it, which is what we want either way.
      repo.transaction(fn ->
        Enum.reduce(Bundle.present_sections(bundle), empty(), fn section, acc ->
          merge(acc, write_section(repo, section, Bundle.section(bundle, section), opts))
        end)
      end)
    end
  end

  @doc "Remove what a bundle wrote, by key. What `down` needs to be real."
  @spec remove(module(), map(), keyword()) :: {:ok, result()} | {:error, term()}
  def remove(repo, bundle, opts \\ []) do
    with {:ok, bundle} <- Bundle.decode(bundle) do
      keys = bundle |> Bundle.section("agents") |> Enum.map(&agent_key/1)
      compositions = bundle |> Bundle.section("compositions") |> Enum.map(&Map.get(&1, "key"))

      remove_agents(repo, keys, opts)
      remove_compositions(repo, compositions, opts)

      {:ok, %{empty() | written: keys ++ compositions}}
    end
  end

  @doc "Remove agents by key."
  @spec remove_agents(module(), [String.t()], keyword()) :: :ok
  def remove_agents(_repo, [], _opts), do: :ok

  def remove_agents(repo, keys, opts) do
    table = table("atelier_agents", opts)
    versions = table("atelier_agent_versions", opts)

    {in_keys, params} = dialect(repo).in_list("key", keys, 1)

    query!(
      repo,
      "DELETE FROM #{versions} WHERE agent_id IN (SELECT id FROM #{table} WHERE #{in_keys})",
      params
    )

    query!(repo, "DELETE FROM #{table} WHERE #{in_keys}", params)
    :ok
  end

  @doc "Remove compositions by key."
  @spec remove_compositions(module(), [String.t()], keyword()) :: :ok
  def remove_compositions(_repo, [], _opts), do: :ok

  def remove_compositions(repo, keys, opts) do
    table = table("atelier_compositions", opts)
    versions = table("atelier_composition_versions", opts)

    {in_keys, params} = dialect(repo).in_list("key", keys, 1)

    query!(
      repo,
      "DELETE FROM #{versions} WHERE composition_id IN " <>
        "(SELECT id FROM #{table} WHERE #{in_keys})",
      params
    )

    query!(repo, "DELETE FROM #{table} WHERE #{in_keys}", params)
    :ok
  end

  ## Sections -------------------------------------------------------------------

  defp write_section(repo, "agents", items, opts),
    do: Enum.reduce(items, empty(), &merge(&2, write_agent(repo, &1, opts)))

  defp write_section(repo, "compositions", items, opts),
    do: Enum.reduce(items, empty(), &merge(&2, write_composition(repo, &1, opts)))

  defp write_section(repo, "tools", items, opts),
    do:
      Enum.reduce(
        items,
        empty(),
        &merge(&2, write_contract(repo, "atelier_tool_contracts", &1, opts))
      )

  defp write_section(repo, "middleware", items, opts),
    do:
      Enum.reduce(
        items,
        empty(),
        &merge(&2, write_contract(repo, "atelier_middleware_contracts", &1, opts))
      )

  # Fixtures and cases hang off a subject that has to exist first, and the
  # sections above have just written it. A case carries its fixture inline, so
  # the two are written together rather than joined by an id that means nothing
  # in another database.
  defp write_section(repo, "cases", items, opts),
    do: Enum.reduce(items, empty(), &merge(&2, write_case(repo, &1, opts)))

  defp write_section(_repo, "fixtures", _items, _opts), do: empty()

  ## Agents ---------------------------------------------------------------------

  defp write_agent(repo, entry, opts) do
    key = agent_key(entry)
    definition = Map.get(entry, "definition", %{})
    hash = Map.get(entry, "content_hash") || canonical_hash(definition)
    now = now()

    case existing_agent(repo, key, opts) do
      nil ->
        agent_id = uuid()
        version_id = uuid()

        insert!(repo, "atelier_agents", opts, %{
          "id" => agent_id,
          "key" => key,
          "name" => Map.get(definition, "name") || key,
          "description" => Map.get(definition, "description"),
          "origin" => Keyword.get(opts, :origin, "imported"),
          "active_version_id" => version_id,
          "inserted_at" => now,
          "updated_at" => now
        })

        insert!(repo, "atelier_agent_versions", opts, %{
          "id" => version_id,
          "agent_id" => agent_id,
          "version" => 1,
          "status" => "published",
          "definition" => definition,
          "content_hash" => hash,
          "format_version" => Map.get(definition, "format_version", 1),
          "origin" => "imported",
          "changelog" => "Imported",
          "published_at" => now,
          "inserted_at" => now,
          "updated_at" => now
        })

        %{empty() | written: [key]}

      agent ->
        conflict(repo, agent, key, definition, hash, opts)
    end
  end

  # Already present. Skip and say so, or land the incoming definition as a draft
  # for somebody to review — never over the live version.
  defp conflict(repo, agent, key, definition, hash, opts) do
    cond do
      Keyword.get(opts, :on_conflict, :skip) != :draft ->
        %{empty() | skipped: [key]}

      agent["live_hash"] == hash ->
        %{empty() | skipped: [key]}

      # The open draft already says this. Importing the same bundle twice is
      # ordinary — a restore retried, a sync run on a schedule — and each one
      # opening another draft version would bury the one somebody is reviewing.
      agent["draft_hash"] == hash ->
        %{empty() | skipped: [key]}

      # A draft is open and says something else. The incoming definition
      # becomes the open draft; the one it replaces stays in the agent's
      # history as a draft version nobody is pointing at, so somebody's
      # part-finished edit is recoverable rather than gone. Reported apart from
      # a plain draft, because a person had work open and now does not.
      agent["draft_hash"] ->
        %{draft(repo, agent, key, definition, hash, opts) | drafted: [], replaced: [key]}

      true ->
        draft(repo, agent, key, definition, hash, opts)
    end
  end

  defp draft(repo, agent, key, definition, hash, opts) do
    version_id = uuid()
    now = now()

    insert!(repo, "atelier_agent_versions", opts, %{
      "id" => version_id,
      "agent_id" => agent["id"],
      "version" => next_version(repo, agent["id"], opts),
      "status" => "draft",
      "definition" => definition,
      "content_hash" => hash,
      "format_version" => Map.get(definition, "format_version", 1),
      "origin" => "imported",
      "changelog" => "Imported as a draft",
      "inserted_at" => now,
      "updated_at" => now
    })

    query!(
      repo,
      "UPDATE #{table("atelier_agents", opts)} SET draft_version_id = $1, updated_at = $2 WHERE id = $3",
      [dump_uuid(repo, version_id), now, dump_uuid(repo, agent["id"])]
    )

    %{empty() | drafted: [key]}
  end

  # A definition written by hand — in a migration, in a bundle assembled
  # elsewhere — is hashed through the same constructor a saved one goes
  # through. Hashing the map as handed over gives a different answer for a
  # definition that merely omits a field it does not set, and a stored hash
  # that disagrees with the definition beside it is wrong for everything that
  # later compares the two: the conflict check here, and an approval bound to
  # a version's content.
  defp canonical_hash(definition) do
    case Definition.from_map(definition) do
      {:ok, parsed} -> Definition.content_hash(parsed)
      _ -> Definition.content_hash(definition)
    end
  end

  defp existing_agent(repo, key, opts) do
    sql = """
    SELECT a.id, live.content_hash, draft.content_hash
    FROM #{table("atelier_agents", opts)} a
    LEFT JOIN #{table("atelier_agent_versions", opts)} live ON live.id = a.active_version_id
    LEFT JOIN #{table("atelier_agent_versions", opts)} draft ON draft.id = a.draft_version_id
    WHERE a.key = $1
    """

    case query!(repo, sql, [key]).rows do
      [[id, live, draft]] ->
        %{"id" => load_uuid(repo, id), "live_hash" => live, "draft_hash" => draft}

      _ ->
        nil
    end
  end

  defp next_version(repo, agent_id, opts) do
    sql =
      "SELECT COALESCE(MAX(version), 0) + 1 FROM #{table("atelier_agent_versions", opts)} WHERE agent_id = $1"

    case query!(repo, sql, [dump_uuid(repo, agent_id)]).rows do
      [[version]] -> version
      _ -> 1
    end
  end

  ## Compositions ---------------------------------------------------------------

  # A composition lands as one published version holding the topology it
  # travelled with. The pattern comes from the file rather than being guessed:
  # a graph imported as a chain would be refused by the chain pattern, and
  # guessing the other way would let an illegal shape through.
  defp write_composition(repo, entry, opts) do
    key = Map.get(entry, "key")
    topology = Map.get(entry, "topology") || %{}
    pattern = Map.get(entry, "pattern") || "chain"
    now = now()

    if composition_exists?(repo, key, opts) do
      %{empty() | skipped: [key]}
    else
      composition_id = uuid()
      version_id = uuid()

      insert!(repo, "atelier_compositions", opts, %{
        "id" => composition_id,
        "key" => key,
        "name" => Map.get(entry, "name") || key,
        "description" => Map.get(entry, "description"),
        "pattern" => pattern,
        "active_version_id" => version_id,
        "inserted_at" => now,
        "updated_at" => now
      })

      insert!(repo, "atelier_composition_versions", opts, %{
        "id" => version_id,
        "composition_id" => composition_id,
        "version" => 1,
        "status" => "published",
        "pattern" => pattern,
        "topology" => topology,
        "content_hash" =>
          Map.get(entry, "content_hash") || Definition.content_hash(%{"topology" => topology}),
        "changelog" => "Imported",
        "published_at" => now,
        "inserted_at" => now,
        "updated_at" => now
      })

      %{empty() | written: [key]}
    end
  end

  defp composition_exists?(repo, key, opts) do
    query!(repo, "SELECT 1 FROM #{table("atelier_compositions", opts)} WHERE key = $1", [key]).rows !=
      []
  end

  ## Contracts ------------------------------------------------------------------

  defp write_contract(repo, table, entry, opts) do
    name = Map.get(entry, "name")

    if contract_exists?(repo, table, name, opts) do
      %{empty() | skipped: [name]}
    else
      now = now()

      insert!(
        repo,
        table,
        opts,
        entry
        |> Map.take(
          ~w(name description status version options mutates_state content_hash inputs output side_effect_free sandbox_mode input_schema kind provenance)
        )
        |> Map.merge(%{"id" => uuid(), "inserted_at" => now, "updated_at" => now})
        |> Map.put_new("version", 1)
        |> Map.put_new("status", "ready")
      )

      %{empty() | written: [name]}
    end
  end

  defp contract_exists?(repo, table, name, opts) do
    query!(repo, "SELECT 1 FROM #{table(table, opts)} WHERE name = $1", [name]).rows != []
  end

  ## Cases ----------------------------------------------------------------------

  # A case carries its fixture inline, by name and input, so it can be run where
  # it lands. Both are written together and keyed by the subject the bundle
  # names, which the sections above have already created.
  defp write_case(repo, entry, opts) do
    with {:ok, columns} <- subject_columns(repo, entry, opts) do
      name = Map.get(entry, "name")

      if case_exists?(repo, columns, name, opts) do
        %{empty() | skipped: [name]}
      else
        fixture_id = write_fixture(repo, Map.get(entry, "fixture"), columns, opts)
        now = now()

        insert!(
          repo,
          "atelier_test_cases",
          opts,
          columns
          |> Map.merge(
            Map.take(
              entry,
              ~w(name description test_class tool_stubs assertions samples pass_threshold required)
            )
          )
          |> Map.merge(%{
            "id" => uuid(),
            "fixture_id" => fixture_id,
            "status" => "active",
            "origin" => "import",
            "inserted_at" => now,
            "updated_at" => now
          })
        )

        %{empty() | written: [name]}
      end
    else
      _ -> empty()
    end
  end

  defp write_fixture(_repo, nil, _columns, _opts), do: nil

  defp write_fixture(repo, fixture, columns, opts) do
    id = uuid()
    now = now()

    insert!(
      repo,
      "atelier_fixtures",
      opts,
      columns
      |> Map.merge(Map.take(fixture, ~w(name description input source)))
      |> Map.merge(%{"id" => id, "inserted_at" => now, "updated_at" => now})
      |> Map.put_new("source", "imported")
    )

    id
  end

  defp case_exists?(repo, columns, name, opts) do
    {clause, params} = subject_clause(repo, columns)

    query!(
      repo,
      "SELECT 1 FROM #{table("atelier_test_cases", opts)} WHERE #{clause} AND name = $#{length(params) + 1}",
      params ++ [name]
    ).rows != []
  end

  defp subject_clause(repo, %{"subject" => "composition", "composition_id" => id}),
    do: {"subject = $1 AND composition_id = $2", ["composition", dump_uuid(repo, id)]}

  defp subject_clause(_repo, %{"subject" => "tool", "tool_name" => name}),
    do: {"subject = $1 AND tool_name = $2", ["tool", name]}

  defp subject_clause(repo, %{"agent_id" => id}),
    do: {"subject = $1 AND agent_id = $2", ["agent", dump_uuid(repo, id)]}

  # A bundle names a case's subject the way a person would — an agent key, a
  # composition key, a tool name — because a row id means nothing in another
  # database.
  defp subject_columns(repo, entry, opts) do
    case {entry["agent_key"], entry["composition_key"], entry["tool_name"]} do
      {key, _, _} when is_binary(key) ->
        with %{"id" => id} <- existing_agent(repo, key, opts),
             do: {:ok, %{"subject" => "agent", "agent_id" => id}}

      {_, key, _} when is_binary(key) ->
        case query!(
               repo,
               "SELECT id FROM #{table("atelier_compositions", opts)} WHERE key = $1",
               [key]
             ).rows do
          [[id]] -> {:ok, %{"subject" => "composition", "composition_id" => load_uuid(repo, id)}}
          _ -> :error
        end

      {_, _, name} when is_binary(name) ->
        {:ok, %{"subject" => "tool", "tool_name" => name}}

      _ ->
        :error
    end
  end

  ## SQL ------------------------------------------------------------------------

  defp insert!(repo, table, opts, row) do
    row = Enum.reject(row, fn {_k, v} -> is_nil(v) end)
    columns = Enum.map_join(row, ", ", fn {k, _} -> "\"#{k}\"" end)
    placeholders = row |> Enum.with_index(1) |> Enum.map_join(", ", fn {_, i} -> "$#{i}" end)
    values = Enum.map(row, fn {k, v} -> encode_value(repo, k, v) end)

    query!(
      repo,
      "INSERT INTO #{table(table, opts)} (#{columns}) VALUES (#{placeholders})",
      values
    )
  end

  # An id the way the driver stores one — a 16-byte binary for Postgres, its text
  # for SQLite — and everything else as the dialect passes it (`dump_value/1`).
  defp encode_value(repo, key, value) when is_binary(value) do
    if String.ends_with?(key, "_id") or key == "id", do: dump_uuid(repo, value), else: value
  end

  defp encode_value(_repo, _key, value), do: value

  # Written once, with Postgres placeholders, and rewritten for the database the
  # repo is on (`Atelier.Dialect.sql/2`).
  defp query!(repo, sql, params) do
    dialect = dialect(repo)

    Ecto.Adapters.SQL.query!(
      repo,
      Atelier.Dialect.sql(dialect, sql),
      Enum.map(params, &dialect.dump_value/1)
    )
  end

  defp dialect(repo), do: Atelier.Dialect.for(repo)

  defp table(name, opts) do
    case Keyword.get(opts, :prefix) do
      nil -> name
      prefix -> "#{prefix}.#{name}"
    end
  end

  defp agent_key(entry), do: entry["key"] || get_in(entry, ["definition", "agent_key"])

  defp uuid, do: Ecto.UUID.generate()
  defp dump_uuid(repo, value), do: dialect(repo).dump_id(value)
  defp load_uuid(repo, value) when is_binary(value), do: dialect(repo).load_id(value)

  defp now, do: DateTime.utc_now()

  defp empty, do: %{written: [], skipped: [], drafted: [], replaced: []}

  defp merge(a, b) do
    %{
      written: a.written ++ b.written,
      skipped: a.skipped ++ b.skipped,
      drafted: a.drafted ++ b.drafted,
      replaced: a.replaced ++ b.replaced
    }
  end
end

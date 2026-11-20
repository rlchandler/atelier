defmodule Atelier.Migration do
  @moduledoc """
  The library's schema, migrated by the host.

  A host adds one small migration that delegates here:

      defmodule MyApp.Repo.Migrations.AddAtelier do
        use Ecto.Migration

        def up, do: Atelier.Migration.up(version: 26)
        def down, do: Atelier.Migration.down(version: 0)
      end

  The same migration on Postgres and SQLite: what differs between them is
  `Atelier.Dialect`'s, chosen from the Repo's adapter. The applied version is
  recorded in `atelier_schema` (v26 on).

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
  @current_version 26

  # The versions that exist as code. Everything between 1 and 24 was squashed
  # into v1 (below), so the next version after the squash is 25, not 2: a host
  # whose old migration files say `to: 2` meant a piece of what v1 now is, and
  # reusing the number for something new would hand them a schema they never
  # asked for.
  @versions [1, 25, 26]

  # The version that created `atelier_schema`, where every version since is
  # recorded. Below it, Postgres recorded a table comment instead.
  @schema_table_version 26

  # The twenty-four versions this library shipped before its first release were
  # squashed into v1. A host that migrated one version per file — which is what
  # the docs asked for — has two dozen migrations calling `to: 2` through
  # `to: 24`, and on a fresh database every one of them used to raise, because
  # there is no v2 to run any more. Those targets are satisfied by v1, so they
  # are answered rather than refused. A target above this is a host asking for a
  # schema this build does not have, which is worth an error.
  @squashed_through 24

  @doc "Migrate up to `:version` (defaults to the newest this build knows)."
  @spec up(keyword()) :: :ok
  def up(opts \\ []) do
    dialect().prefix!(opts)
    target = opts |> Keyword.get(:version, @current_version) |> clamp!()
    applied = migrated_version(opts)

    if applied < target do
      change(applied + 1, target, :up, opts)
    end

    :ok
  end

  @doc "Migrate down to `:version` (defaults to removing everything)."
  @spec down(keyword()) :: :ok
  def down(opts \\ []) do
    dialect().prefix!(opts)

    target =
      opts
      |> Keyword.get(:version, @initial_version - 1)
      |> then(&if &1 == 0, do: 0, else: clamp!(&1))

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
    repo = Keyword.get_lazy(opts, :repo, &migration_or_configured_repo/0)

    case Atelier.Dialect.for(repo).columns(repo, "atelier_traces", opts) do
      {:ok, present} ->
        Atelier.Correlation.names() |> Enum.reject(&(to_string(&1) in present))

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc """
  Import a bundle from a migration.

  Takes a path or the JSON itself. Writes every section the bundle carries and
  returns what it wrote, so a host's initial import is three lines and no table
  name crosses the line:

      def up, do: Atelier.Migration.import_bundle(@bundle)

  Skips anything the database already has, so re-running is harmless. Never
  publishes over a live version.
  """
  @spec import_bundle(String.t(), keyword()) :: map()
  def import_bundle(path_or_json, opts \\ []) do
    path_or_json |> read_bundle() |> import_decoded(opts)
  end

  @doc """
  Import definitions written out in the migration itself.

  For a host whose agents are few enough to read in place. **Every value must
  be a literal** — a prompt fetched by calling into application code has a
  different answer once somebody edits that module, and a setup months later
  then builds a different database from the same commit.

      def up do
        Atelier.Migration.import_definitions([
          %{agent_key: "support:triage", system_prompt: "You triage…", model: %{…}}
        ])
      end
  """
  @spec import_definitions([map()], keyword()) :: map()
  def import_definitions(definitions, opts \\ []) when is_list(definitions) do
    definitions
    |> Enum.map(&%{"definition" => normalise_definition(&1)})
    |> then(&%{"kind" => "atelier_bundle", "format_version" => 1, "agents" => &1})
    |> import_decoded(opts)
  end

  @doc """
  Import tool contracts written out in the migration itself.

  The catalog half of a tool: name, description, and the input schema the
  model sees. The other half is a module implementing `Atelier.Tool`, listed
  under `config :atelier, tools:`. Literal values only, for the same reason as
  `import_definitions/2`; string keys throughout, because that is how the
  schema is stored and sent.

      def up do
        Atelier.Migration.import_tools([
          %{
            name: "clock",
            description: "The current time, in UTC.",
            input_schema: %{"type" => "object", "properties" => %{}},
            output: %{"type" => "string"}
          }
        ])
      end

  A contract already present under a name is left alone.
  """
  @spec import_tools([map()], keyword()) :: map()
  def import_tools(tools, opts \\ []) when is_list(tools) do
    tools = Enum.map(tools, &normalise_contract/1)

    %{"kind" => "atelier_bundle", "format_version" => 1, "tools" => tools}
    |> import_decoded(opts)
  end

  @doc """
  Change published definitions from a migration.

  For a change every environment must make the same way — a model that moved,
  a middleware option that became a context variable. `changes` is a list of
  `{agent_key, fields}`, and `fields` is a map of definition fields to set on
  top of the agent's live definition: `model`, `fallback_models`,
  `context_variables`, `middleware`, `system_prompt`, any of them.

      def up do
        Atelier.Migration.update_definitions(
          [{"support", %{model: %{"provider" => "anthropic", "model" => "claude-sonnet-4-6"}}}],
          changelog: "Support answers on Sonnet now"
        )
      end

  Each agent gets a new **published** version, origin `"migration"`, carrying
  `:changelog`, and it becomes live. That is a publish with no change request,
  which the library refuses at runtime; from a migration file in a reviewed
  commit it is the same trust as the import that put the agent there. An agent
  the database does not have raises, because a migration that silently skips
  one environment's agent is how environments drift.
  """
  @spec update_definitions([{String.t(), map()}], keyword()) :: [{String.t(), pos_integer()}]
  def update_definitions(changes, opts \\ []) when is_list(changes) do
    ensure_tables!(opts)
    changelog = Keyword.get(opts, :changelog, "Updated by a migration")

    for {key, fields} <- changes do
      agent =
        Atelier.Definitions.get_agent_by_key(key) ||
          raise ArgumentError, "no agent #{inspect(key)} in this database to update"

      {:ok, live, current} = Atelier.Definitions.active_definition(key)

      definition =
        Atelier.Definition.new!(Map.merge(Atelier.Definition.to_map(live), stringify(fields)))

      {:ok, version} =
        Atelier.Definitions.create_version(agent, definition,
          status: "published",
          origin: "migration",
          changelog: changelog,
          parent_version_id: current.id
        )

      agent
      |> Atelier.Schema.Agent.changeset(%{active_version_id: version.id})
      |> Atelier.Config.repo!().update!()

      Atelier.Activations.activate(agent.id, version.id, actor_id: "migration", reason: changelog)
      # This node's cache only. A migration runs before the nodes that would
      # hear a broadcast are up — and without PubSub running, which is where
      # a broadcast would fail.
      Atelier.Resolver.invalidate_local(key)
      {key, version.version}
    end
  end

  @doc """
  Re-pin compositions to their agents' live versions, from a migration.

  A published composition pins an agent version per node, so a node's agent
  moving — through `update_definitions/2`, say — changes nothing the
  composition runs until it is republished. This is that republish: a new
  **published** version whose nodes pin each agent's current live version (a
  node that follows live keeps following), made live, with `:changelog`.

      def up do
        Atelier.Migration.update_definitions([...], changelog: "Steps stream")
        Atelier.Migration.repin_compositions(["infra_build"], changelog: "Steps stream")
      end

  With `follow_live: true`, every node follows its agent's live version
  instead of pinning one: an agent published afterwards (a migration's
  `update_definitions/2`) is what the composition runs, with no re-pin.

  A composition the database does not have, or one with no live version, raises.
  """
  @spec repin_compositions([String.t()], keyword()) :: [{String.t(), pos_integer()}]
  def repin_compositions(keys, opts \\ []) when is_list(keys) do
    ensure_tables!(opts)
    changelog = Keyword.get(opts, :changelog, "Re-pinned by a migration")
    follow_live? = Keyword.get(opts, :follow_live, false)

    for key <- keys do
      composition =
        Atelier.Compositions.get(key) ||
          raise ArgumentError, "no composition #{inspect(key)} in this database to re-pin"

      live =
        Atelier.Compositions.active_version(key) ||
          raise ArgumentError, "composition #{inspect(key)} has no live version to re-pin"

      # Dropping the pin is what makes `create_version/3` pin to the agent's
      # live version; a node that follows live carries no pin either way. The
      # edges travel unchanged, because re-pinning is about versions and not
      # about shape.
      topology = Map.put(live.topology, "nodes", unpinned(live.topology, follow_live?))

      {:ok, version} =
        Atelier.Compositions.create_version(composition, topology,
          status: "published",
          changelog: changelog
        )

      version =
        version
        |> Atelier.Schema.CompositionVersion.changeset(%{
          published_at: DateTime.utc_now(),
          published_by: "migration"
        })
        |> Atelier.Config.repo!().update!()

      {:ok, _composition} = Atelier.Compositions.activate(composition, version)

      Enum.each(
        Atelier.Compositions.Topology.nodes(version.topology),
        &Atelier.Resolver.invalidate_local(&1["agent_key"])
      )

      {key, version.version}
    end
  end

  defp unpinned(topology, true) do
    Enum.map(
      Atelier.Compositions.Topology.nodes(topology),
      &(&1 |> Map.put("agent_version", nil) |> Map.put("follow_live", true))
    )
  end

  defp unpinned(topology, false) do
    Enum.map(Atelier.Compositions.Topology.nodes(topology), fn
      %{"agent_version" => nil} = node ->
        node |> Map.delete("agent_version") |> Map.put("follow_live", true)

      node ->
        Map.delete(node, "agent_version")
    end)
  end

  @doc "Remove tool contracts by name, for a migration that imported them inline."
  @spec remove_tools([String.t()], keyword()) :: :ok
  def remove_tools(names, opts \\ []) when is_list(names) do
    table =
      case Keyword.get(opts, :prefix) do
        nil -> ~s("atelier_tool_contracts")
        prefix -> ~s("#{prefix}"."atelier_tool_contracts")
      end

    repo = migration_repo()
    sql = Atelier.Dialect.sql(Atelier.Dialect.for(repo), "DELETE FROM #{table} WHERE name = $1")

    for name <- names do
      Ecto.Adapters.SQL.query!(repo, sql, [name])
    end

    :ok
  end

  @doc "Remove what `import_bundle/2` wrote, so `down` is real."
  @spec remove_bundle(String.t(), keyword()) :: map()
  def remove_bundle(path_or_json, opts \\ []) do
    bundle = read_bundle(path_or_json)

    case Atelier.Bundle.Writer.remove(migration_repo(), bundle, migration_opts(opts)) do
      {:ok, result} -> result
      {:error, reason} -> raise ArgumentError, "cannot read the bundle: #{inspect(reason)}"
    end
  end

  @doc "Remove agents by key, for a migration that imported them inline."
  @spec remove_definitions([String.t()], keyword()) :: :ok
  def remove_definitions(keys, opts \\ []) when is_list(keys),
    do: Atelier.Bundle.Writer.remove_agents(migration_repo(), keys, migration_opts(opts))

  @doc """
  Write a composition out in the migration itself.

  The counterpart to `import_definitions/2`, and it goes after it: creating a
  version pins each node to the agent version live at that moment, so the
  agents have to be there already.

  Each entry names a `key`, a `pattern`, and the arrangement in that pattern's
  own authored form — for a chain, the list of steps. The version is published
  and made live, because a migration is not a proposal.

      Atelier.Migration.import_compositions([
        %{
          key: "story",
          name: "Story",
          pattern: "chain",
          authored: [
            %{"label" => "Outline", "agent_key" => "story:outline"},
            %{"label" => "Write", "agent_key" => "story:draft", "gate" => "approval"}
          ]
        }
      ])

  Skips a composition the database already has, so re-running is harmless.
  """
  @spec import_compositions([map()], keyword()) :: [{String.t(), :written | :skipped}]
  def import_compositions(compositions, opts \\ []) when is_list(compositions) do
    ensure_tables!(opts)

    for entry <- compositions do
      entry = Map.new(entry, fn {k, v} -> {to_string(k), v} end)
      key = Map.fetch!(entry, "key")

      if Atelier.Compositions.get(key) do
        {key, :skipped}
      else
        {:ok, composition, version} =
          Atelier.Compositions.create(
            key,
            Map.get(entry, "pattern", "chain"),
            Map.fetch!(entry, "authored"),
            name: Map.get(entry, "name"),
            description: Map.get(entry, "description"),
            supplied: Map.get(entry, "supplied", ["messages"]),
            status: "published",
            changelog: Map.get(entry, "changelog", "Imported by a migration")
          )

        {:ok, _} = Atelier.Compositions.activate(composition, version)
        {key, :written}
      end
    end
  end

  @doc "Remove compositions by key, for a migration that wrote them out."
  @spec remove_compositions([String.t()], keyword()) :: :ok
  def remove_compositions(keys, opts \\ []) when is_list(keys),
    do: Atelier.Bundle.Writer.remove_compositions(migration_repo(), keys, migration_opts(opts))

  defp import_decoded(bundle, opts) do
    ensure_tables!(opts)

    case Atelier.Bundle.Writer.write(migration_repo(), bundle, migration_opts(opts)) do
      {:ok, result} ->
        result

      {:error, {:unsupported_format, found, known}} ->
        raise ArgumentError,
              "this bundle is format v#{found}; this build of Atelier reads up to v#{known}"

      {:error, reason} ->
        raise ArgumentError, "cannot read the bundle: #{inspect(reason)}"
    end
  end

  defp read_bundle(path_or_json) do
    if String.starts_with?(String.trim_leading(path_or_json), "{"),
      do: path_or_json,
      else: File.read!(path_or_json)
  end

  # A definition written inline is a plain map; it goes through the same
  # constructor a stored one does, so a typo fails the migration rather than
  # landing a definition nothing can build.
  defp normalise_definition(attrs) do
    attrs |> Atelier.Definition.new!() |> Atelier.Definition.to_map()
  end

  # A contract goes through the schema's own changeset, so a migration that
  # misspells a field fails there rather than writing a row nothing can read.
  defp normalise_contract(attrs) do
    attrs = stringify(attrs)
    changeset = Atelier.Schema.ToolContract.changeset(%Atelier.Schema.ToolContract{}, attrs)

    if changeset.valid? do
      # What the changeset derived — the content hash, an input schema built
      # from `inputs` — travels with the row, the way it does in a bundle.
      contract = Ecto.Changeset.apply_changes(changeset)

      Map.merge(attrs, %{
        "input_schema" => contract.input_schema,
        "inputs" => contract.inputs,
        "content_hash" => contract.content_hash,
        "status" => contract.status,
        "version" => contract.version
      })
    else
      raise ArgumentError,
            "invalid tool contract #{inspect(attrs["name"])}: #{inspect(changeset.errors)}"
    end
  end

  defp stringify(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp stringify(other), do: other

  # A node naming an agent nothing has is a composition that imports cleanly and
  # fails on its first run, several deploys from the migration that wrote it.
  # An import before the schema exists is a missing-relation error three frames
  # deep; saying so plainly is cheaper than reading it.
  defp ensure_tables!(opts) do
    if migrated_version(opts) == 0 do
      raise ArgumentError,
            "Atelier's tables are not there yet — put Atelier.Migration.up/1 in an " <>
              "earlier migration than this import"
    end
  end

  # Inside a migration the repo is the one the migration is running against,
  # which is not necessarily the configured one — `mix ecto.migrate -r` names
  # it, and a release migrating two repos runs the same file twice. Outside
  # one, `Ecto.Migration.repo/0` raises rather than returning nil, so the check
  # is for the runner the migration puts in the process dictionary.
  defp migration_repo do
    case Process.get(:ecto_migration) do
      %{runner: _} -> apply(Ecto.Migration, :repo, [])
      _ -> Atelier.Config.repo!()
    end
  end

  defp migration_opts(opts), do: Keyword.take(opts, [:prefix, :on_conflict])

  @doc "The newest schema version this build of the library knows about."
  @spec current_version() :: pos_integer()
  def current_version, do: @current_version

  @doc """
  The schema version currently applied.

  Read from `atelier_schema` (v26 on). A Postgres database migrated by an older
  build has no such table and recorded its version as a comment on
  `atelier_agent_versions`; that is read instead, so an upgrade finds where it
  starts. Nothing recorded at all is version 0.
  """
  @spec migrated_version(keyword()) :: non_neg_integer()
  def migrated_version(opts \\ []) do
    repo = Keyword.get_lazy(opts, :repo, &migration_or_configured_repo/0)
    dialect = Atelier.Dialect.for(repo)

    # Asked first rather than caught: a failed query inside a migration's
    # transaction aborts it, so the first `up/1` on a fresh database would fail
    # on the very check meant to make it safe.
    if dialect.table_exists?(repo, "atelier_schema", opts) do
      case repo.query("SELECT version FROM #{schema_table(opts)}", [], log: false) do
        {:ok, %{rows: [[version] | _]}} -> version
        _ -> 0
      end
    else
      dialect.legacy_version(repo, opts) || 0
    end
  rescue
    _ -> 0
  end

  defp schema_table(opts) do
    case Keyword.get(opts, :prefix) do
      nil -> "atelier_schema"
      prefix -> "#{prefix}.atelier_schema"
    end
  end

  defp change(from, to, direction, opts) do
    steps =
      @versions
      |> Enum.filter(&(&1 in min(from, to)..max(from, to)//1))
      |> then(&if direction == :down, do: Enum.reverse(&1), else: &1)

    # Ecto queues a migration's DDL and runs it at the end, or at `flush/0`.
    # A version that reads or writes rows — v22 seeds the assistant through the
    # bundle writer — needs the tables the versions before it created to exist
    # by then, which one `Atelier.migrate(to: N)` spanning both did not
    # guarantee: the host had only ever migrated one version per file, and the
    # README's single call failed on a fresh database with "relation
    # atelier_agents does not exist".
    for step <- steps do
      flush()
      apply(module_for(step), direction, [opts])
    end

    record_version(direction, to, opts)
  end

  defp record_version(:up, version, opts), do: do_record_version(version, opts)

  # Down to the version below the lowest one removed — which is not `version - 1`
  # once the numbering has a gap in it.
  defp record_version(:down, version, opts) do
    below = @versions |> Enum.filter(&(&1 < version)) |> List.last()
    do_record_version(below || 0, opts)
  end

  # In `atelier_schema` from v26 on, and on SQLite always — a SQLite database
  # has no comments to fall back on, so it gets the table from its first
  # migration. A Postgres database taken back below v26 records the comment the
  # builds before v26 read.
  defp do_record_version(version, opts) do
    dialect = dialect()

    if version >= @schema_table_version or dialect == Atelier.Dialect.SQLite do
      table = schema_table(opts)

      if dialect == Atelier.Dialect.SQLite,
        do: execute("CREATE TABLE IF NOT EXISTS #{table} (version INTEGER NOT NULL)", "")

      execute("DELETE FROM #{table}", "")
      execute("INSERT INTO #{table} (version) VALUES (#{version})", "")
    else
      dialect.record_legacy_version(version, opts)
    end
  end

  defp dialect, do: Atelier.Dialect.for(migration_or_configured_repo())

  # A version the squash folded into v1 is already applied by v1. One that never
  # existed is a mistake worth naming.
  defp clamp!(version) when is_integer(version) and version >= @initial_version do
    cond do
      version in @versions -> version
      version <= @squashed_through -> @initial_version
      true -> raise ArgumentError, unknown_version(version)
    end
  end

  defp clamp!(version), do: raise(ArgumentError, unknown_version(version))

  defp unknown_version(version) do
    "Atelier has no schema version #{inspect(version)}. This build ships " <>
      "#{Enum.map_join(@versions, ", ", &"v#{&1}")}; v1 is the squash of " <>
      "everything up to v#{@squashed_through}."
  end

  defp module_for(1), do: Atelier.Migrations.V1
  defp module_for(25), do: Atelier.Migrations.V25
  defp module_for(26), do: Atelier.Migrations.V26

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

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

  alias Atelier.Migration.ChainBuilder

  @initial_version 1
  @current_version 24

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
  Re-pin chains to their agents' live versions, from a migration.

  A published chain pins an agent version per step, so a step's agent moving
  — through `update_definitions/2`, say — changes nothing the chain runs
  until the chain is republished. This is that republish: a new **published**
  chain version whose steps pin each agent's current live version (a step
  that follows live keeps following), made live, with `:changelog`.

      def up do
        Atelier.Migration.update_definitions([...], changelog: "Steps stream")
        Atelier.Migration.repin_chains(["infra_build"], changelog: "Steps stream")
      end

  A chain the database does not have, or one with no live version, raises.
  """
  @spec repin_chains([String.t()], keyword()) :: [{String.t(), pos_integer()}]
  def repin_chains(keys, opts \\ []) when is_list(keys) do
    ensure_tables!(opts)
    changelog = Keyword.get(opts, :changelog, "Re-pinned by a migration")

    for key <- keys do
      chain =
        Atelier.Chains.get(key) ||
          raise ArgumentError, "no chain #{inspect(key)} in this database to re-pin"

      live =
        Atelier.Chains.active_version(key) ||
          raise ArgumentError, "chain #{inspect(key)} has no live version to re-pin"

      # Dropping the pin is what makes `create_version/3` pin to the agent's
      # live version; a step that follows live carries no pin either way.
      steps =
        Enum.map(live.steps, fn step ->
          case step do
            %{"agent_version" => nil} ->
              step |> Map.delete("agent_version") |> Map.put("follow_live", true)

            _ ->
              Map.delete(step, "agent_version")
          end
        end)

      {:ok, version} =
        Atelier.Chains.create_version(chain, steps, status: "published", changelog: changelog)

      version =
        version
        |> Atelier.Schema.ChainVersion.changeset(%{
          published_at: DateTime.utc_now(),
          published_by: "migration"
        })
        |> Atelier.Config.repo!().update!()

      {:ok, _chain} = Atelier.Chains.activate(chain, version)
      Enum.each(version.steps, &Atelier.Resolver.invalidate_local(&1["agent_key"]))
      {key, version.version}
    end
  end

  @doc "Remove tool contracts by name, for a migration that imported them inline."
  @spec remove_tools([String.t()], keyword()) :: :ok
  def remove_tools(names, opts \\ []) when is_list(names) do
    table =
      case Keyword.get(opts, :prefix) do
        nil -> ~s("atelier_tool_contracts")
        prefix -> ~s("#{prefix}"."atelier_tool_contracts")
      end

    for name <- names do
      Ecto.Adapters.SQL.query!(migration_repo(), "DELETE FROM #{table} WHERE name = $1", [name])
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
  Import chains written out in the migration itself.

  The counterpart to `import_definitions/2`, for the arrangement rather than the
  agents. Run it **after** the agents its steps name, in the same migration or
  an earlier one: a step pins an agent version, and there is nothing to pin to
  otherwise.

      def up do
        Atelier.Migration.import_definitions([...])

        Atelier.Migration.import_chains([
          %{
            key: "infra_build",
            name: "Infrastructure build",
            steps: [
              %{name: "Generate list", agent_key: "infra_build:generate"},
              %{name: "Run plan", agent_key: "infra_build:run-plan", gate: "approval"}
            ]
          }
        ])
      end

  `position` is filled in from the order of the list, and `agent_version`
  defaults to `1` — the version an import writes. A step that should follow its
  agent's live version instead says `follow_live: true`.

  Raises when a step names an agent this database does not have, because the
  alternative is a chain that imports cleanly and fails on its first run.
  """
  @spec import_chains([map()], keyword()) :: map()
  def import_chains(chains, opts \\ []) when is_list(chains) do
    chains = Enum.map(chains, &normalise_chain/1)

    ensure_step_agents!(chains, opts)

    %{"kind" => "atelier_bundle", "format_version" => 1, "chains" => chains}
    |> import_decoded(opts)
  end

  @doc "Remove chains by key, for a migration that imported them inline."
  @spec remove_chains([String.t()], keyword()) :: :ok
  def remove_chains(keys, opts \\ []) when is_list(keys),
    do: Atelier.Bundle.Writer.remove_chains(migration_repo(), keys, migration_opts(opts))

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

  # Both front doors run through the builder: a map handed straight to
  # `import_chains/2` is held to the same checks as one written out with it,
  # rather than having a second, laxer way in.
  defp normalise_chain(attrs) do
    attrs = stringify(attrs)

    ChainBuilder.new()
    |> put_key(attrs)
    |> put_if(:name, attrs["name"])
    |> put_if(:description, attrs["description"])
    |> add_steps(Map.get(attrs, "steps", []))
    |> ChainBuilder.build()
  end

  defp put_key(chain, %{"key" => key}) when is_binary(key) and key != "",
    do: ChainBuilder.key(chain, key)

  defp put_key(_chain, attrs),
    do: raise(ArgumentError, "a chain needs a key: #{inspect(attrs)}")

  defp put_if(chain, _fun, nil), do: chain
  defp put_if(chain, fun, value), do: apply(ChainBuilder, fun, [chain, value])

  defp add_steps(chain, steps) when is_list(steps),
    do: Enum.reduce(steps, chain, &ChainBuilder.add_step(&2, &1))

  defp add_steps(_chain, other),
    do: raise(ArgumentError, "a chain's steps must be a list, got: #{inspect(other)}")

  defp stringify(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp stringify(other), do: other

  # A step naming an agent nothing has is a chain that imports cleanly and
  # fails on its first run, several deploys from the migration that wrote it.
  defp ensure_step_agents!(chains, opts) do
    keys =
      for chain <- chains, step <- chain["steps"], key = step["agent_key"], do: key

    missing = Enum.reject(Enum.uniq(keys), &agent_exists?(&1, opts))

    if missing != [] do
      raise ArgumentError,
            "these chain steps name agents this database does not have: " <>
              "#{Enum.join(missing, ", ")}. Import the agents first — a step pins " <>
              "an agent version, and there is nothing to pin to otherwise."
    end
  end

  defp agent_exists?(key, opts) do
    table =
      case Keyword.get(opts, :prefix) do
        nil -> ~s("atelier_agents")
        prefix -> ~s("#{prefix}"."atelier_agents")
      end

    query = "SELECT 1 FROM #{table} WHERE key = $1"

    Ecto.Adapters.SQL.query!(migration_repo(), query, [key]).rows != []
  end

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
  defp module_for(22), do: Atelier.Migrations.V22
  defp module_for(23), do: Atelier.Migrations.V23
  defp module_for(24), do: Atelier.Migrations.V24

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

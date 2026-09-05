defmodule Mix.Tasks.Atelier.Export do
  @shortdoc "Write agent definitions and test cases into the repository"

  @moduledoc """
  Export definitions and test cases as deterministic JSON under the test tree.

      mix atelier.export
      mix atelier.export --agent conversation
      mix atelier.export --check

  This is what replaces the file bundle, and it takes over the bundle's job
  exactly: committed files under `priv/`, describing what production runs,
  readable with no database, diffable in a pull request — and, because `priv/`
  ships in a release, available as the offline baseline when the database cannot
  answer.

  `test/` would have been the wrong home for that reason alone: a release does
  not contain it, so a fallback living there is a fallback that is missing
  precisely when it is needed.

  `--check` re-exports and compares against what is committed, exiting non-zero
  on drift. Provenance timestamps are ignored in that comparison — they move on
  every export by design, and a check that reported them would cry wolf daily.

  ## Options

    * `--agent` — one agent key; omit for all
    * `--path` — output directory (default `priv/agent_definitions`)
    * `--check` — compare without writing; non-zero exit on drift

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  alias Atelier.Definitions
  alias Atelier.Export
  alias Atelier.Tests

  @switches [agent: :string, path: :string, check: :boolean]
  @default_path "priv/agent_definitions"

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {opts, _rest, _invalid} = OptionParser.parse(argv, switches: @switches)

    path = opts[:path] || @default_path
    File.mkdir_p!(path)

    check? = opts[:check] == true

    drifted =
      opts[:agent]
      |> agents()
      |> Enum.flat_map(&export_agent(&1, path, check?))
      |> Kernel.++(export_contracts(path, check?, opts[:agent]))
      |> Kernel.++(export_tool_cases(path, check?, opts[:agent]))
      |> Kernel.++(export_chain_cases(path, check?, opts[:agent]))

    cond do
      check? and drifted != [] ->
        Mix.shell().error("Drifted from the committed export:\n  " <> Enum.join(drifted, "\n  "))
        Mix.raise("agent export is out of date — run mix atelier.export")

      check? ->
        Mix.shell().info("Export is up to date.")

      true ->
        Mix.shell().info("Exported to #{path}.")
    end
  end

  defp agents(nil), do: Definitions.list_agents()

  defp agents(key) do
    case Definitions.get_agent_by_key(key) do
      nil -> Mix.raise("no agent #{inspect(key)}")
      agent -> [agent]
    end
  end

  defp export_agent(agent, path, check?) do
    {:ok, definition, version} = Definitions.active_definition(agent.key)

    definition_file = Path.join(path, "#{slug(agent.key)}.json")

    contents =
      Export.definition(definition,
        environment: Application.get_env(:atelier, :environment_label, "local"),
        version: version.version,
        fetched_at: DateTime.utc_now()
      )

    cases = Tests.list(agent.id)

    case_file = Path.join(path, "#{slug(agent.key)}.cases.json")

    case_contents =
      Export.test_cases(cases,
        agent_key: agent.key,
        fixtures: Atelier.Fixtures.list(agent.id),
        environment: Application.get_env(:atelier, :environment_label, "local"),
        fetched_at: DateTime.utc_now()
      )

    [{definition_file, contents}]
    |> then(fn files ->
      if cases == [], do: files, else: files ++ [{case_file, case_contents}]
    end)
    |> Enum.flat_map(&write_or_check(&1, check?))
  end

  # Contracts are exported once, not per agent: a tool is a shared thing, and a
  # copy per agent would be several files disagreeing about the same schema.
  defp export_contracts(_path, _check?, agent) when is_binary(agent), do: []

  defp export_contracts(path, check?, _agent) do
    contents =
      Export.tool_contracts(Atelier.Tools.list(),
        environment: Application.get_env(:atelier, :environment_label, "local"),
        fetched_at: DateTime.utc_now()
      )

    write_or_check({Path.join(path, "tools.json"), contents}, check?)
  end

  # A tool's cases in one file per tool, a chain's in one per chain — the same
  # shape as an agent's, keyed by what the subject is keyed by.
  defp export_tool_cases(_path, _check?, agent) when is_binary(agent), do: []

  defp export_tool_cases(path, check?, _agent) do
    for contract <- Atelier.Tools.list(),
        subject = Atelier.Subject.tool(contract.name),
        cases = Tests.list(subject),
        cases != [],
        reduce: [] do
      acc ->
        contents =
          Export.test_cases(cases,
            tool_name: contract.name,
            fixtures: Atelier.Fixtures.list(subject),
            environment: Application.get_env(:atelier, :environment_label, "local"),
            fetched_at: DateTime.utc_now()
          )

        acc ++
          write_or_check(
            {Path.join(path, "tool_#{slug(contract.name)}.cases.json"), contents},
            check?
          )
    end
  end

  defp export_chain_cases(_path, _check?, agent) when is_binary(agent), do: []

  defp export_chain_cases(path, check?, _agent) do
    for chain <- Atelier.Chains.list(),
        subject = Atelier.Subject.chain(chain),
        cases = Tests.list(subject),
        cases != [],
        reduce: [] do
      acc ->
        contents =
          Export.test_cases(cases,
            chain_key: chain.key,
            fixtures: Atelier.Fixtures.list(subject),
            environment: Application.get_env(:atelier, :environment_label, "local"),
            fetched_at: DateTime.utc_now()
          )

        acc ++
          write_or_check(
            {Path.join(path, "chain_#{slug(chain.key)}.cases.json"), contents},
            check?
          )
    end
  end

  defp write_or_check({file, contents}, true) do
    if File.exists?(file) and not Export.changed?(File.read!(file), contents),
      do: [],
      else: [file]
  end

  defp write_or_check({file, contents}, _check?) do
    # Only write when the content actually changed, so an export leaves the
    # working tree clean and file mtimes stop being noise.
    unless File.exists?(file) and not Export.changed?(File.read!(file), contents) do
      File.write!(file, contents)
    end

    []
  end

  defp slug(key), do: String.replace(key, ~r/[^a-zA-Z0-9]+/, "_")
end

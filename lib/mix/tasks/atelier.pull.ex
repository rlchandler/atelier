defmodule Mix.Tasks.Atelier.Pull do
  @shortdoc "Pull agent definitions from another environment"

  @moduledoc """
  Pull definitions from a registered environment and land them here as drafts.

      mix atelier.pull --from production
      mix atelier.pull --from production --agent conversation
      mix atelier.pull --from staging --agent conversation --version 4

  Landing is landing, not adopting: a pulled definition arrives as a draft and
  reaches production only through a change request here. That is the same rule
  the HTTP endpoint enforces, and this task deliberately has no way around it —
  a CLI flag that skipped review would be the hole the whole design avoids.

  ## Options

    * `--from` — the registered environment to pull from (required)
    * `--agent` — one agent key; omit to pull every agent the peer runs
    * `--version` — a specific published version rather than what is live
    * `--dry-run` — report what would move without moving it

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  alias Atelier.Environments
  alias Atelier.Transfer.Client

  @switches [from: :string, agent: :string, version: :integer, dry_run: :boolean]

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {opts, _rest, _invalid} = OptionParser.parse(argv, switches: @switches)

    name = opts[:from] || Mix.raise("--from is required")

    environment =
      Environments.get(name) || Mix.raise("no environment registered as #{inspect(name)}")

    case Client.compare(environment) do
      {:ok, comparison} -> pull(environment, comparison, opts)
      {:error, reason} -> Mix.raise("could not reach #{name}: #{inspect(reason)}")
    end
  end

  defp pull(environment, comparison, opts) do
    targets =
      comparison
      |> Enum.filter(&(&1["there"] != nil))
      |> filter_agent(opts[:agent])
      |> Enum.reject(&(&1["state"] == "identical" and is_nil(opts[:version])))

    if targets == [] do
      Mix.shell().info("Nothing to pull — everything here matches #{environment.name}.")
    else
      report(targets, environment)
      unless opts[:dry_run], do: Enum.each(targets, &land(environment, &1, opts))
    end
  end

  defp filter_agent(entries, nil), do: entries
  defp filter_agent(entries, key), do: Enum.filter(entries, &(&1["agent_key"] == key))

  defp report(targets, environment) do
    Mix.shell().info("From #{environment.name}:")

    for entry <- targets do
      Mix.shell().info("  #{entry["state"]}\t#{entry["agent_key"]}")
    end
  end

  defp land(environment, entry, opts) do
    key = entry["agent_key"]

    case Client.pull(environment, key, version: opts[:version]) do
      {:ok, result} ->
        Mix.shell().info("  landed #{key} as #{result.version.status} v#{result.version.version}")
        report_findings(result.findings)

      {:error, reason} ->
        Mix.shell().error("  failed #{key}: #{inspect(reason)}")
    end
  end

  # Findings are printed rather than raised: an unrunnable draft is a reasonable
  # thing to have pulled, and the publish gate is where it stops.
  defp report_findings([]), do: :ok

  defp report_findings(findings) do
    for %{detail: detail} <- findings, do: Mix.shell().info("    note: #{detail}")
  end
end

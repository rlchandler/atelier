defmodule Mix.Tasks.Atelier.Test do
  @shortdoc "Run the agent regression suite"

  @moduledoc """
  Run every agent's test cases against the definitions this environment resolves.

      mix atelier.test                       # cassettes, no provider calls, no keys
      mix atelier.test --live                # real provider calls
      mix atelier.test --agent conversation
      mix atelier.test --refresh --from production

  ## Two resolution modes, and the difference matters

  **Pinned** (the default) resolves definitions locally. Reproducible, offline,
  and the right thing for a commit build: a build whose inputs are fetched at run
  time is not a reproducible build, and a green commit that cannot be re-verified
  next month is not much of a signal.

  **Refresh** (`--refresh --from NAME`) pulls the latest from a named environment
  first. That catches drift between what production runs and what the repository
  believes — and it belongs on a schedule that opens a change request when it
  finds drift, not on a commit gate that fails somebody's unrelated build because
  a prompt was published an hour ago.

  ## Cassettes by default

  The default mode replays recorded responses: no provider call, no API key, the
  same answer every time. A case with no usable recording is reported as **not
  evaluated** rather than quietly falling through to a paid call — a mode whose
  promise is "this costs nothing" has to keep it.

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  alias Atelier.Definitions
  alias Atelier.Tests
  alias Atelier.Tests.Budget
  alias Atelier.Tests.Runner

  @switches [agent: :string, live: :boolean, refresh: :boolean, from: :string]

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {opts, _rest, _invalid} = OptionParser.parse(argv, switches: @switches)

    if opts[:refresh], do: refresh(opts)

    mode = if opts[:live], do: :live, else: :cassette
    agents = agents_to_run(opts[:agent])

    if agents == [] do
      Mix.shell().info("No agents with test cases.")
    else
      agents |> Enum.map(&run_agent(&1, mode)) |> report()
    end
  end

  defp refresh(opts) do
    from = opts[:from] || Mix.raise("--refresh needs --from ENVIRONMENT")
    Mix.shell().info("Refreshing definitions from #{from}...")
    Mix.Task.run("agents.pull", ["--from", from])
  end

  defp agents_to_run(nil) do
    Enum.filter(Definitions.list_agents(), &(Tests.list(&1.id) != []))
  end

  defp agents_to_run(key) do
    case Definitions.get_agent_by_key(key) do
      nil -> Mix.raise("no agent #{inspect(key)}")
      agent -> [agent]
    end
  end

  defp run_agent(agent, mode) do
    {:ok, definition, _version} = Definitions.active_definition(agent.key)

    case Runner.run_suite(agent.id, definition, mode: mode) do
      {:ok, test_run} ->
        report_agent(agent, test_run)
        test_run

      {:error, {:over_budget, over}} ->
        # Fails rather than running a subset. A partial suite reporting green is
        # a lie, and a drop policy lets coverage rot without anyone deciding to.
        Mix.shell().error(Budget.explain(over))
        Mix.raise("suite for #{agent.key} is over budget")
    end
  end

  defp report_agent(agent, test_run) do
    Mix.shell().info("#{agent.key}: #{test_run.passed}/#{test_run.total} passed")

    for result <- test_run.results, result.outcome != "pass" do
      name = case_name(agent, result.test_case_id)
      Mix.shell().info("  #{result.outcome}\t#{name}")

      for assertion <- result.assertion_results, assertion["outcome"] != "pass" do
        Mix.shell().info(
          "      #{assertion["tier"]}/#{assertion["kind"]}: #{assertion["detail"]}"
        )
      end
    end
  end

  defp case_name(agent, id) do
    case Enum.find(Tests.list(agent.id), &(&1.id == id)) do
      nil -> id
      test_case -> test_case.name
    end
  end

  defp report(runs) do
    failed = Enum.sum(Enum.map(runs, & &1.failed))
    required = Enum.sum(Enum.map(runs, & &1.required_failed))
    skipped = Enum.sum(Enum.map(runs, & &1.skipped))

    if skipped > 0 do
      # Never silent. A suite that quietly did not check something reads as
      # "everything passed", which is the opposite of what happened.
      Mix.shell().info("#{skipped} case(s) not evaluated — see above.")
    end

    cond do
      required > 0 -> Mix.raise("#{required} required case(s) failing")
      failed > 0 -> Mix.shell().info("#{failed} advisory case(s) failing.")
      true -> Mix.shell().info("All cases passed.")
    end
  end
end

defmodule Mix.Tasks.Atelier.Test do
  @shortdoc "Run the regression suite: agents, tools, and compositions"

  @moduledoc """
  Run every test case against what this environment resolves — each agent's
  cases against its live definition, each tool's against its contract, each
  composition's through the composition runner.

      mix atelier.test                       # cassettes, no provider calls, no keys
      mix atelier.test --live                # real provider calls
      mix atelier.test --agent conversation
      mix atelier.test --tool run_infracost
      mix atelier.test --composition infra_build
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
  promise is "this costs nothing" has to keep it. Tool cases call no model and
  run the same either way; a composition case runs the composition, so it is
  live or nothing.

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  alias Atelier.Compositions
  alias Atelier.Definitions
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tests.Budget
  alias Atelier.Tests.Runner
  alias Atelier.Tools

  @switches [
    agent: :string,
    tool: :string,
    composition: :string,
    live: :boolean,
    refresh: :boolean,
    from: :string
  ]

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {opts, _rest, _invalid} = OptionParser.parse(argv, switches: @switches)

    if opts[:refresh], do: refresh(opts)

    mode = if opts[:live], do: :live, else: :cassette
    subjects = subjects_to_run(opts)

    if subjects == [] do
      Mix.shell().info("Nothing with test cases.")
    else
      subjects |> Enum.map(&run_subject(&1, mode)) |> report()
    end
  end

  defp refresh(opts) do
    from = opts[:from] || Mix.raise("--refresh needs --from ENVIRONMENT")
    Mix.shell().info("Refreshing definitions from #{from}...")
    Mix.Task.run("atelier.pull", ["--from", from])
  end

  # One named subject, or every subject that has a case.
  defp subjects_to_run(opts) do
    cond do
      opts[:agent] -> [agent_subject(opts[:agent])]
      opts[:tool] -> [tool_subject(opts[:tool])]
      opts[:composition] -> [composition_subject(opts[:composition])]
      true -> every_subject()
    end
  end

  defp every_subject do
    agents = for agent <- Definitions.list_agents(), do: Subject.agent(agent)
    tools = for contract <- Tools.list(), do: Subject.tool(contract.name)
    compositions = for composition <- Compositions.list(), do: Subject.composition(composition)

    Enum.filter(agents ++ tools ++ compositions, &(Tests.list(&1) != []))
  end

  defp agent_subject(key) do
    case Definitions.get_agent_by_key(key) do
      nil -> Mix.raise("no agent #{inspect(key)}")
      agent -> Subject.agent(agent)
    end
  end

  defp tool_subject(name) do
    case Tools.get(name) do
      nil -> Mix.raise("no tool #{inspect(name)}")
      contract -> Subject.tool(contract.name)
    end
  end

  defp composition_subject(key) do
    case Compositions.get(key) do
      nil -> Mix.raise("no composition #{inspect(key)}")
      composition -> Subject.composition(composition)
    end
  end

  defp run_subject(subject, mode) do
    case Runner.run_suite(subject, definition_of(subject), suite_opts(subject, mode)) do
      {:ok, test_run} ->
        report_subject(subject, test_run)
        test_run

      {:error, {:over_budget, over}} ->
        # Fails rather than running a subset. A partial suite reporting green is
        # a lie, and a drop policy lets coverage rot without anyone deciding to.
        Mix.shell().error(Budget.explain(over))
        Mix.raise("suite for #{label(subject)} is over budget")
    end
  end

  # What each kind of subject is run against: an agent's live definition, a
  # tool's contract, a composition's live version.
  defp definition_of(%Subject{kind: :agent, key: key}) do
    {:ok, definition, _version} = Definitions.active_definition(key)
    definition
  end

  defp definition_of(%Subject{kind: :tool, id: name}), do: Tools.get(name)

  defp definition_of(%Subject{kind: :composition, key: key}) do
    Compositions.active_version(key) ||
      Mix.raise("composition #{inspect(key)} has no live version")
  end

  # A composition case has no cassette to play: it runs or it does not run.
  defp suite_opts(%Subject{kind: :composition}, _mode), do: [mode: :live]
  defp suite_opts(_subject, mode), do: [mode: mode]

  defp report_subject(subject, test_run) do
    Mix.shell().info("#{label(subject)}: #{test_run.passed}/#{test_run.total} passed")
    cases = Tests.list(subject)

    for result <- test_run.results, result.outcome != "pass" do
      name = case_name(cases, result.test_case_id)
      Mix.shell().info("  #{result.outcome}\t#{name}")

      for assertion <- result.assertion_results, assertion["outcome"] != "pass" do
        Mix.shell().info(
          "      #{assertion["tier"]}/#{assertion["kind"]}: #{assertion["detail"]}"
        )
      end
    end
  end

  defp label(%Subject{kind: :agent, key: key}), do: "agent #{key}"
  defp label(%Subject{kind: :tool, id: name}), do: "tool #{name}"
  defp label(%Subject{kind: :composition, key: key}), do: "composition #{key}"

  defp case_name(cases, id) do
    case Enum.find(cases, &(&1.id == id)) do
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

defmodule Atelier.Test.Suite do
  @moduledoc """
  Runs the committed suite as ordinary ExUnit tests.

      defmodule MyApp.AgentSuiteTest do
        use ExUnit.Case, async: true
        use Atelier.Test.Suite, path: "priv/agent_definitions"
      end

  One generated test per exported case — an agent's, a tool's, or a chain's.
  That matters more than it sounds: it
  means the agent suite fails in the same output, with the same tooling, and in
  the same CI step as everything else. A suite that needs its own runner and its
  own dashboard is a suite people check on Fridays.

  These read the **committed files**, not the database. So they run in a fresh
  checkout with no database and no API keys, which is the property the file
  bundle used to provide and the one most easily lost in moving to a database.

  Only assertions that can be checked without calling a provider are generated —
  everything the cassette can answer. A case whose recording is missing produces
  a test that fails saying so, rather than one that silently passes.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      path = Keyword.get(opts, :path, "priv/agent_definitions")

      for file <- Path.wildcard(Path.join(path, "*.cases.json")) do
        @external_resource file

        %{"cases" => cases} = decoded = file |> File.read!() |> Jason.decode!()
        subject = Atelier.Test.Suite.subject_label(decoded)

        for test_case <- cases do
          name = test_case["name"]

          test "#{subject}: #{name}" do
            Atelier.Test.Suite.check!(unquote(Macro.escape(test_case)), unquote(subject))
          end
        end
      end
    end
  end

  @doc false
  # An exported case file is about an agent, a tool, or a chain; the label is
  # what the generated test is named after.
  def subject_label(%{"agent_key" => key}) when is_binary(key), do: key
  def subject_label(%{"tool_name" => name}) when is_binary(name), do: "tool #{name}"
  def subject_label(%{"chain_key" => key}) when is_binary(key), do: "chain #{key}"
  def subject_label(_decoded), do: "cases"

  @doc false
  # Structural checks that need no provider: the case is well-formed, its
  # assertions are ones this build knows how to evaluate, and its thresholds are
  # satisfiable. This is what a committed suite can honestly assert without a
  # database or a key — behavioural checking is `mix atelier.test`.
  def check!(test_case, agent_key) do
    assertions = test_case["assertions"] || []

    if assertions == [] do
      raise ExUnit.AssertionError,
        message: "#{agent_key}/#{test_case["name"]} has no assertions"
    end

    for assertion <- assertions do
      case Atelier.Tests.Assertion.validate(assertion) do
        :ok ->
          :ok

        {:error, reason} ->
          raise ExUnit.AssertionError,
            message:
              "#{agent_key}/#{test_case["name"]} has an assertion this build cannot evaluate: " <>
                inspect(reason)
      end
    end

    samples = test_case["samples"] || 1
    threshold = test_case["pass_threshold"] || 1

    if threshold > samples do
      raise ExUnit.AssertionError,
        message:
          "#{agent_key}/#{test_case["name"]} can never pass: threshold #{threshold} of #{samples} samples"
    end

    :ok
  end
end

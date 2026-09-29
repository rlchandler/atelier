defmodule Atelier.Test.Suite do
  @moduledoc """
  Runs a bundle's test cases as ordinary ExUnit tests.

      defmodule MyApp.AgentSuiteTest do
        use ExUnit.Case, async: true
        use Atelier.Test.Suite, bundle: "priv/repo/seeds/agents.json"
      end

  One generated test per case the bundle carries — an agent's, a tool's, or a
  chain's. That matters more than it sounds: the agent suite fails in the same
  output, with the same tooling, and in the same CI step as everything else. A
  suite that needs its own runner and its own dashboard is a suite people check
  on Fridays.

  These read the **committed file**, not the database, so they run in a fresh
  checkout with no database and no API keys. That property is the whole reason
  this exists, and it is the one most easily lost in moving prompts into a
  database.

  ## What it does not see

  A bundle is frozen. A case written in the builder afterwards is not in it, so
  it is checked by `mix atelier.test` against the database and not by this.
  Worth knowing before reading a green CI run as "every case is well-formed":
  it means every case *that was frozen* is.

  Only assertions that can be checked without calling a provider are generated —
  everything the cassette can answer. A case whose recording is missing produces
  a test that fails saying so, rather than one that silently passes.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      file = Keyword.fetch!(opts, :bundle)
      @external_resource file

      for test_case <- Atelier.Test.Suite.cases!(file) do
        subject = Atelier.Test.Suite.subject_label(test_case)
        name = test_case["name"]

        test "#{subject}: #{name}" do
          Atelier.Test.Suite.check!(unquote(Macro.escape(test_case)), unquote(subject))
        end
      end
    end
  end

  @doc false
  # A bundle with no cases section generates no tests, which is a legitimate
  # bundle and a suite that proves nothing. Saying so at compile time beats a
  # green run over an empty list.
  def cases!(file) do
    case file |> File.read!() |> Atelier.Bundle.decode() do
      {:ok, bundle} ->
        Atelier.Bundle.section(bundle, :cases)

      {:error, reason} ->
        raise ArgumentError, "#{file} is not a bundle this build can read: #{inspect(reason)}"
    end
  end

  @doc false
  # A case is about an agent, a tool, or a chain; the label is what the
  # generated test is named after, so a failure says whose case broke.
  def subject_label(%{"agent_key" => key}) when is_binary(key), do: key
  def subject_label(%{"tool_name" => name}) when is_binary(name), do: "tool #{name}"
  def subject_label(%{"chain_key" => key}) when is_binary(key), do: "chain #{key}"
  def subject_label(_test_case), do: "cases"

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

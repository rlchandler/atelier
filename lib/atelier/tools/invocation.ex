defmodule Atelier.Tools.Invocation do
  @moduledoc """
  Exercising one tool on its own — no agent, no model, no prompt.

  Two levels, and the difference between them is the whole safety story.

  **Schema conformance** asks whether the contract accepts the arguments it
  claims to. It executes nothing, costs nothing, needs no key, and is available
  for every tool including the ones that must never be run. For something like
  `run_opentofu` it is the only honest assertion available, and it is not a
  consolation prize: "the contract says `path` is required and the model keeps
  omitting it" is a real bug that this catches.

  **Invocation** runs the implementation. Gated by
  `Atelier.Tools.invocable?/1`, which is true for a tool declared
  side-effect-free and for one that has declared *how* it can be run safely — a
  scratch workspace, a dry-run flag. A tool with neither is never invoked, and
  the absence of a declaration reads as a refusal rather than as permission.

  The result is shaped like an agent run, so every existing assertion, result
  row, and report works unchanged.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Schema.Run
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.ToolContract
  alias Atelier.Tools

  @doc """
  Run a tool case, as far as it is safe to.

  Always performs the schema check. Invokes only when the contract permits it and
  the case actually asks for a result — a case whose assertions are all
  schema-level should not cause an execution nobody wanted.
  """
  @spec run(TestCase.t()) :: Run.t()
  def run(%TestCase{} = test_case) do
    args = test_case.arguments || %{}

    case Tools.get(test_case.tool_name) do
      nil ->
        failed(test_case, "no contract named #{test_case.tool_name}")

      contract ->
        schema = check_schema(contract, args)

        if wants_result?(test_case) and schema.valid? do
          invoke(test_case, contract, args, schema)
        else
          # Schema-only, or the arguments never passed the contract in the first
          # place: running the tool on arguments it rejects would be testing the
          # implementation's tolerance for garbage, not its behaviour.
          schema_only(test_case, args, schema)
        end
    end
  end

  @doc """
  Whether a case's arguments satisfy the contract.

  Deliberately a simple structural check — required keys and declared types — not
  a full JSON Schema implementation. A tool contract that needs `oneOf` and
  conditional subschemas to describe its inputs is a tool contract a model will
  also struggle with, and pulling in a validator to support that would be
  enabling the wrong thing.
  """
  @spec check_schema(ToolContract.t(), map()) :: %{valid?: boolean(), errors: [String.t()]}
  def check_schema(%ToolContract{input_schema: schema}, args) do
    required = Map.get(schema, "required") || []
    properties = Map.get(schema, "properties") || %{}

    missing = for key <- required, not Map.has_key?(args, key), do: "missing #{key}"

    wrong_type =
      for {key, value} <- args,
          spec = Map.get(properties, key),
          is_map(spec),
          declared = spec["type"],
          is_binary(declared),
          not matches_type?(value, declared),
          do: "#{key} should be #{declared}"

    unexpected =
      if Map.get(schema, "additionalProperties") == false do
        for {key, _value} <- args, not Map.has_key?(properties, key), do: "unexpected #{key}"
      else
        []
      end

    errors = missing ++ wrong_type ++ unexpected
    %{valid?: errors == [], errors: errors}
  end

  defp wants_result?(%TestCase{assertions: assertions}) do
    Enum.any?(assertions, &(&1["tier"] == "tool_result"))
  end

  defp invoke(test_case, contract, args, schema) do
    if Tools.invocable?(contract) do
      started = System.monotonic_time(:millisecond)
      result = Config.tool_registry!().invoke(test_case.tool_name, args, %{})
      elapsed = System.monotonic_time(:millisecond) - started

      case result do
        {:ok, value} -> completed(test_case, args, schema, value, elapsed)
        {:ok, value, _processed} -> completed(test_case, args, schema, value, elapsed)
        {:error, reason} -> errored(test_case, args, schema, reason, elapsed)
      end
    else
      # The refusal is the feature. A tool that has not said how it can be run
      # safely is not run, and the case says so rather than reporting a pass
      # nobody earned.
      failed(
        test_case,
        "#{test_case.tool_name} has not declared a sandbox, so it is never invoked"
      )
    end
  end

  defp completed(test_case, args, schema, value, elapsed) do
    %Run{
      status: "completed",
      latency_ms: elapsed,
      token_usage: %{},
      request: request(test_case, args),
      response: response(schema, %{"result" => value})
    }
  end

  defp errored(test_case, args, schema, reason, elapsed) do
    %Run{
      status: "error",
      error: to_string_reason(reason),
      latency_ms: elapsed,
      token_usage: %{},
      request: request(test_case, args),
      response: response(schema, %{})
    }
  end

  defp schema_only(test_case, args, schema) do
    %Run{
      status: if(schema.valid?, do: "completed", else: "error"),
      error: if(schema.valid?, do: nil, else: Enum.join(schema.errors, "; ")),
      token_usage: %{},
      request: request(test_case, args),
      response: response(schema, %{})
    }
  end

  defp failed(test_case, message) do
    %Run{
      status: "error",
      error: message,
      token_usage: %{},
      request: request(test_case, test_case.arguments || %{}),
      response: %{}
    }
  end

  defp request(test_case, args) do
    %{"tool" => test_case.tool_name, "arguments" => args}
  end

  defp response(schema, extra) do
    Map.merge(%{"schema_valid" => schema.valid?, "schema_errors" => schema.errors}, extra)
  end

  defp matches_type?(value, "string"), do: is_binary(value)
  defp matches_type?(value, "integer"), do: is_integer(value)
  defp matches_type?(value, "number"), do: is_number(value)
  defp matches_type?(value, "boolean"), do: is_boolean(value)
  defp matches_type?(value, "array"), do: is_list(value)
  defp matches_type?(value, "object"), do: is_map(value)
  # A type this build does not recognise is not a type this build should fail on.
  defp matches_type?(_value, _other), do: true

  defp to_string_reason(reason) when is_binary(reason), do: reason
  defp to_string_reason(reason), do: inspect(reason)
end

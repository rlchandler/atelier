defmodule Atelier.ContextTest do
  @moduledoc """
  Context variables: the two renderers agree, and the runtime's is the one
  every production build goes through.

  The builder has always filled `{{name}}` from a fixture when running an
  experiment. The runtime once did not: it passed `definition.system_prompt`
  verbatim, so a variable that rendered correctly in an experiment reached the
  model as four literal characters and a word. These are the tests that were
  missing: the same substitution asserted on both sides.
  """

  use Atelier.DataCase, async: false

  import ExUnit.CaptureLog

  alias Atelier.Definition

  defp definition(prompt, variables) do
    %Definition{
      agent_key: "test_agent",
      system_prompt: prompt,
      model: %{"provider" => "grok", "model" => "grok-3"},
      context_variables: Atelier.context_variable_list(variables)
    }
  end

  describe "the library's two renderers" do
    test "both substitute a declared variable the same way" do
      definition = definition("Advising {{tenant}}.", [%{name: "tenant", required: true}])
      context = %{"tenant" => "Acme"}

      assert {:ok, "Advising Acme."} = Atelier.system_prompt(definition, context)
      assert {"Advising Acme.", []} = Atelier.system_prompt_leniently(definition, context)
    end

    test "both fall back to a declared default" do
      definition =
        definition("Region {{region}}.", [%{name: "region", required: true, default: "us-east-1"}])

      assert {:ok, "Region us-east-1."} = Atelier.system_prompt(definition, %{})
      assert {"Region us-east-1.", []} = Atelier.system_prompt_leniently(definition, %{})
    end

    test "they disagree only on a missing required value, which is the point" do
      definition = definition("Advising {{tenant}}.", [%{name: "tenant", required: true}])

      # Strict, for a person waiting to be told their fixture is incomplete.
      assert {:error, {:missing_required_context, ["tenant"]}} =
               Atelier.system_prompt(definition, %{})

      # Lenient, for a hot path where refusing to render means refusing to build
      # an agent and taking a conversation down over a configuration gap.
      assert {"Advising .", ["tenant"]} = Atelier.system_prompt_leniently(definition, %{})
    end

    test "an undeclared placeholder is left alone by both" do
      definition = definition("Literally {{braces}}.", [])

      assert {:ok, "Literally {{braces}}."} = Atelier.system_prompt(definition, %{})
      assert {"Literally {{braces}}.", []} = Atelier.system_prompt_leniently(definition, %{})
    end

    test "an optional variable with no value renders blank without complaint" do
      definition = definition("Hello {{nickname}}.", [%{name: "nickname", required: false}])

      assert {:ok, "Hello ."} = Atelier.system_prompt(definition, %{})
      assert {"Hello .", []} = Atelier.system_prompt_leniently(definition, %{})
    end

    test "atom-keyed context works, because the runtime's maps are atom-keyed" do
      definition = definition("Run {{run_id}}.", [%{name: "run_id", required: true}])

      assert {"Run abc-123.", []} =
               Atelier.system_prompt_leniently(definition, %{run_id: "abc-123"})
    end
  end

  describe "the runtime's renderer, which every production build goes through" do
    defp built_prompt(definition, context) do
      {:ok, agent} = Atelier.build_agent(definition, agent_id: "ctx-test", context: context)

      agent.base_system_prompt
    end

    test "fills what it has" do
      definition = definition("Advising {{tenant}}.", [%{name: "tenant", required: true}])

      assert built_prompt(definition, %{"tenant" => "Acme"}) == "Advising Acme."
    end

    test "renders a missing required value blank rather than raising" do
      definition = definition("Advising {{tenant}}.", [%{name: "tenant", required: true}])

      assert capture_log(fn ->
               assert built_prompt(definition, %{}) == "Advising ."
             end) =~ "no value for tenant"
    end

    test "the log names the agent, so the gap is findable without a stacktrace" do
      definition =
        definition("{{a}} {{b}}", [%{name: "a", required: true}, %{name: "b", required: true}])

      log = capture_log(fn -> built_prompt(definition, %{}) end)

      assert log =~ "test_agent"
      assert log =~ "a, b"
    end

    test "says nothing when there is nothing to say" do
      definition = definition("No variables here.", [])

      assert capture_log(fn ->
               assert built_prompt(definition, %{}) == "No variables here."
             end) == ""
    end
  end
end

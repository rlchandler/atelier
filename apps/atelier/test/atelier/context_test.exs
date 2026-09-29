defmodule Atelier.ContextTest do
  @moduledoc """
  Context variables, as the builder renders them.

  The other half — the runtime's renderer, which every production build goes
  through — is `Atelier.Sagents.ContextTest`, because building an agent is the
  adapter's. The two have to agree, and they are asserted against the same
  cases on both sides.
  """

  use Atelier.Test.DataCase, async: false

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
end

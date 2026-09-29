defmodule Atelier.RequestTest do
  use ExUnit.Case, async: true

  alias Atelier.Definition
  alias Atelier.Request

  defp definition(overrides \\ %{}) do
    Definition.new!(
      Map.merge(
        %{
          agent_key: "conversation",
          system_prompt: "You help {{account_name}}.",
          context_variables: [
            %{"name" => "account_name", "required" => true},
            %{"name" => "tone", "default" => "warm"}
          ],
          model: %{"provider" => "grok", "model" => "grok-3", "temperature" => 0.5}
        },
        overrides
      )
    )
  end

  defp input(context \\ %{}) do
    %{"messages" => [%{"role" => "user", "content" => "hi"}], "context" => context}
  end

  describe "context variables" do
    test "are filled from the fixture" do
      {:ok, request} = Request.build(definition(), input(%{"account_name" => "Acme"}))

      assert request["system"] == "You help Acme."
    end

    test "fall back to their declared default" do
      {:ok, system} =
        Request.render_system(
          definition(%{system_prompt: "Be {{tone}}."}),
          %{"account_name" => "Acme"}
        )

      assert system == "Be warm."
    end

    test "a missing required variable is an error, not a prompt with a hole in it" do
      assert {:error, {:missing_required_context, ["account_name"]}} =
               Request.build(definition(), input())
    end

    test "an undeclared placeholder is left alone" do
      {:ok, request} =
        Request.build(
          definition(%{system_prompt: "Use {{curly}} braces.", context_variables: []}),
          input()
        )

      assert request["system"] == "Use {{curly}} braces."
    end
  end

  describe "the request" do
    test "carries the definition's provider and model" do
      {:ok, request} = Request.build(definition(), input(%{"account_name" => "A"}))

      assert request["provider"] == "grok"
      assert request["model"] == "grok-3"
      assert request["params"]["temperature"] == 0.5
    end

    test "a model override replaces the definition's, which is how N models run at once" do
      {:ok, request} =
        Request.build(definition(), input(%{"account_name" => "A"}),
          model: %{"provider" => "anthropic", "model" => "claude-sonnet-4-6"}
        )

      assert request["provider"] == "anthropic"
      assert request["model"] == "claude-sonnet-4-6"
    end

    test "carries tools as schemas and has nowhere to put a function" do
      tools = [%{"name" => "search", "parameters_schema" => %{"type" => "object"}}]

      {:ok, request} =
        Request.build(definition(), Map.put(input(%{"account_name" => "A"}), "tools", tools))

      assert request["tools"] == tools
      refute Enum.any?(request["tools"], &Map.has_key?(&1, "function"))
    end

    test "omits params that were never set rather than sending nulls" do
      {:ok, request} =
        Request.build(
          definition(%{model: %{"provider" => "grok", "model" => "grok-3"}}),
          input(%{"account_name" => "A"})
        )

      assert request["params"] == %{}
    end
  end
end

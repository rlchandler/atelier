defmodule Atelier.DefinitionTest do
  use ExUnit.Case, async: true

  alias Atelier.Definition

  defp fixture(overrides \\ %{}) do
    Definition.new!(
      Map.merge(
        %{
          agent_key: "conversation",
          name: "Conversation",
          system_prompt: "You are helpful.",
          tools: ["search"],
          model: %{"provider" => "grok", "model" => "grok-3"}
        },
        overrides
      )
    )
  end

  describe "new/1" do
    test "requires an agent key" do
      assert {:error, {:invalid_agent_key, nil}} = Definition.new(%{name: "x"})
      assert {:error, {:invalid_agent_key, ""}} = Definition.new(%{agent_key: ""})
    end

    test "rejects unknown fields rather than ignoring them" do
      assert {:error, {:unknown_definition_fields, [:__unknown__]}} =
               Definition.new(%{"agent_key" => "a", "sytem_prompt" => "typo"})
    end

    test "normalises context variables" do
      definition =
        fixture(%{context_variables: [%{"name" => "account_name", "required" => true}]})

      assert [%{name: "account_name", required: true, type: :string}] =
               definition.context_variables
    end

    test "stamps the current format version" do
      assert fixture().format_version == Definition.format_version()
    end
  end

  describe "content_hash/1" do
    test "is stable across map insertion order" do
      a = fixture(%{model: %{"provider" => "grok", "model" => "grok-3"}})
      b = fixture(%{model: %{"model" => "grok-3", "provider" => "grok"}})

      assert Definition.content_hash(a) == Definition.content_hash(b)
    end

    test "changes when any field changes" do
      base = Definition.content_hash(fixture())

      refute base == Definition.content_hash(fixture(%{system_prompt: "You are terse."}))
      refute base == Definition.content_hash(fixture(%{tools: ["search", "write"]}))
      refute base == Definition.content_hash(fixture(%{model: %{"model" => "grok-4"}}))
    end

    test "is order-sensitive for lists, because tool order is meaningful" do
      refute Definition.content_hash(fixture(%{tools: ["a", "b"]})) ==
               Definition.content_hash(fixture(%{tools: ["b", "a"]}))
    end

    test "survives a round trip through the wire format" do
      definition = fixture(%{context_variables: [%{"name" => "x"}]})
      {:ok, restored} = definition |> Definition.to_map() |> Definition.from_map()

      assert Definition.content_hash(definition) == Definition.content_hash(restored)
    end

    test "is a lowercase sha256 hex digest" do
      assert Definition.content_hash(fixture()) =~ ~r/\A[0-9a-f]{64}\z/
    end
  end

  describe "canonical_form/1" do
    test "sorts map keys and keeps list order" do
      assert Definition.canonical_form(%{"b" => 1, "a" => 2}) == [["a", 2], ["b", 1]]
      assert Definition.canonical_form([3, 1, 2]) == [3, 1, 2]
    end

    test "renders atoms as strings so a keyword and a string map agree" do
      assert Definition.canonical_form(%{a: :b}) == [["a", "b"]]
    end
  end

  describe "to_map/1" do
    test "emits string keys only, so it is JSON-safe as written" do
      map = Definition.to_map(fixture())

      assert Enum.all?(Map.keys(map), &is_binary/1)
      assert {:ok, _} = Jason.encode(map)
    end
  end
end

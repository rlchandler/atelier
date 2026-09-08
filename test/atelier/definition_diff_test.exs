defmodule Atelier.Definition.DiffTest do
  use ExUnit.Case, async: true

  alias Atelier.Definition
  alias Atelier.Definition.Diff

  defp definition(overrides \\ %{}) do
    Definition.new!(
      Map.merge(
        %{
          agent_key: "conversation",
          system_prompt: "You are helpful.",
          tools: ["search", "write"],
          model: %{"provider" => "grok", "model" => "grok-3", "temperature" => 0.7},
          middleware: [%{"module" => "A"}, %{"module" => "B"}]
        },
        overrides
      )
    )
  end

  test "an unchanged definition reports identical and nothing else" do
    diff = Diff.compare(definition(), definition())

    assert diff["identical"]
    assert diff["changed"] == []
    refute Map.has_key?(diff, "system_prompt")
  end

  test "reports only what moved" do
    diff = Diff.compare(definition(), definition(%{system_prompt: "You are terse."}))

    assert diff["changed"] == ["system_prompt"]
    assert diff["system_prompt"]["from"] == "You are helpful."
    assert diff["system_prompt"]["to"] == "You are terse."
    refute Map.has_key?(diff, "tools")
    refute diff["identical"]
  end

  test "names the model key that changed, not just 'the model'" do
    diff =
      Diff.compare(
        definition(),
        definition(%{model: %{"provider" => "grok", "model" => "grok-3", "temperature" => 0.2}})
      )

    assert diff["changed"] == ["model.temperature"]
    assert [%{"key" => "temperature", "from" => 0.7, "to" => 0.2}] = diff["model"]
  end

  test "separates added from removed tools" do
    diff = Diff.compare(definition(), definition(%{tools: ["search", "run_infracost"]}))

    assert diff["tools"]["added"] == ["run_infracost"]
    assert diff["tools"]["removed"] == ["write"]
  end

  test "calls a reorder a reorder rather than a wholesale replacement" do
    diff = Diff.compare(definition(), definition(%{tools: ["write", "search"]}))

    assert diff["tools"]["reordered"]
    assert diff["tools"]["added"] == []
    assert diff["tools"]["order"] == ["write", "search"]
  end

  test "reports middleware by module name" do
    diff = Diff.compare(definition(), definition(%{middleware: [%{"module" => "A"}]}))

    assert diff["middleware"]["removed"] == ["B"]
  end

  test "splits context variables into added, removed, and changed" do
    base = definition(%{context_variables: [%{"name" => "a"}, %{"name" => "b"}]})

    candidate =
      definition(%{
        context_variables: [%{"name" => "a", "required" => true}, %{"name" => "c"}]
      })

    diff = Diff.compare(base, candidate)

    assert diff["context_variables"]["added"] == ["c"]
    assert diff["context_variables"]["removed"] == ["b"]
    assert diff["context_variables"]["changed"] == ["a"]
  end

  test "carries each moved context variable in full, so a reviewer reads what it is" do
    base = definition(%{context_variables: [%{"name" => "old"}]})

    candidate =
      definition(%{
        context_variables: [
          %{
            "name" => "workdir",
            "description" => "The run's working directory.",
            "required" => true,
            "source" => "the build run"
          }
        ]
      })

    variables = Diff.compare(base, candidate)["context_variables"]["variables"]

    assert [added, removed] = variables

    assert added["change"] == "added"
    assert added["name"] == "workdir"
    assert added["from"] == nil
    assert added["to"]["description"] == "The run's working directory."
    assert added["to"]["required"] == true
    assert added["to"]["source"] == "the build run"

    assert removed["change"] == "removed"
    assert removed["name"] == "old"
    assert removed["to"] == nil
    assert removed["from"]["name"] == "old"
  end

  test "a variable held as a plain map still serialises" do
    # A definition built by hand can hold one; serialising it is not the
    # moment to find that out.
    base = definition(%{context_variables: []})
    candidate = definition(%{context_variables: [%{"name" => "workdir", "required" => true}]})

    assert [%{"name" => "workdir", "to" => %{"required" => true}}] =
             Diff.compare(base, candidate)["context_variables"]["variables"]
  end

  test "changed?/2 agrees with the content hash" do
    refute Diff.changed?(definition(), definition())
    assert Diff.changed?(definition(), definition(%{system_prompt: "x"}))
  end
end

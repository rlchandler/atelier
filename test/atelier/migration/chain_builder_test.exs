defmodule Atelier.Migration.ChainBuilderTest do
  @moduledoc """
  Writing a chain out in a migration.

  The map shape it produces is easy to get subtly wrong and the mistakes are
  silent: a misspelled option is a step with no verification, a repeated name
  makes `repair`'s `step:` ambiguous. What is defended here is that those raise,
  and that what comes out is the shape `import_chains/2` already took.
  """

  use ExUnit.Case, async: true

  alias Atelier.Migration.ChainBuilder

  defp chain(steps \\ [[name: "Draft", agent_key: "notes:draft"]]) do
    Enum.reduce(
      steps,
      ChainBuilder.new() |> ChainBuilder.key("notes"),
      &ChainBuilder.add_step(&2, &1)
    )
  end

  describe "building" do
    test "numbers the steps in the order they were written" do
      built =
        ChainBuilder.new()
        |> ChainBuilder.key("notes")
        |> ChainBuilder.name("Release notes")
        |> ChainBuilder.add_step(name: "Draft", agent_key: "notes:draft")
        |> ChainBuilder.add_step(name: "Review", agent_key: "notes:review")
        |> ChainBuilder.build()

      assert built["key"] == "notes"
      assert built["name"] == "Release notes"
      assert Enum.map(built["steps"], & &1["position"]) == [1, 2]
      assert Enum.map(built["steps"], & &1["name"]) == ["Draft", "Review"]
    end

    test "names the chain after its key when nothing else is given" do
      assert chain() |> ChainBuilder.build() |> Map.fetch!("name") == "notes"
    end

    test "omits a description nobody gave" do
      refute chain() |> ChainBuilder.build() |> Map.has_key?("description")

      assert chain()
             |> ChainBuilder.description("Writes them.")
             |> ChainBuilder.build()
             |> Map.fetch!("description") == "Writes them."
    end

    test "pins to version 1, which is the version an import writes" do
      assert [%{"agent_version" => 1}] = chain() |> ChainBuilder.build() |> Map.fetch!("steps")
    end

    test "a step may follow live instead, or name its own version" do
      following =
        chain([[name: "Draft", agent_key: "notes:draft", follow_live: true]])
        |> ChainBuilder.build()

      pinned =
        chain([[name: "Draft", agent_key: "notes:draft", agent_version: 4]])
        |> ChainBuilder.build()

      assert [%{"agent_version" => nil}] = following["steps"]
      assert [%{"agent_version" => 4}] = pinned["steps"]
    end

    test "carries the step settings the runner reads, as strings" do
      built =
        chain([
          [
            name: "Draft",
            agent_key: "notes:draft",
            gate: :approval,
            verify: "prose",
            handoff: :last_message,
            repair: %{max: 3, step: "Draft"},
            context: ["workdir"]
          ]
        ])
        |> ChainBuilder.build()

      # Atoms are convenient to write and are not what the database holds, so
      # they are converted here rather than by whatever happens to store them.
      assert [step] = built["steps"]
      assert step["gate"] == "approval"
      assert step["handoff"] == "last_message"
      assert step["repair"] == %{"max" => 3, "step" => "Draft"}
      assert step["context"] == ["workdir"]
    end

    test "leaves out what was not asked for" do
      # A step carrying `"gate" => nil` reads as a step with a gate to anybody
      # scanning the JSON, and the runner has to know better.
      [step] = chain() |> ChainBuilder.build() |> Map.fetch!("steps")

      refute Map.has_key?(step, "gate")
      refute Map.has_key?(step, "verify")
      refute Map.has_key?(step, "repair")
    end

    test "builds from data, which is most of why it is not a macro" do
      steps = [{"Draft", "notes:draft"}, {"Review", "notes:review"}]

      built =
        Enum.reduce(steps, ChainBuilder.new() |> ChainBuilder.key("notes"), fn {name, key},
                                                                               chain ->
          ChainBuilder.add_step(chain, name: name, agent_key: key)
        end)
        |> ChainBuilder.build()

      assert length(built["steps"]) == 2
    end
  end

  describe "what it refuses" do
    test "an option this build does not know" do
      # The whole point. `verfy: "plan"` in a hand-written map is a step with no
      # verification and no complaint, found when a build ships something nobody
      # checked.
      assert_raise ArgumentError, ~r/does not know: :verfy/, fn ->
        chain([[name: "Draft", agent_key: "notes:draft", verfy: "plan"]])
      end
    end

    test "a step with no name or no agent" do
      assert_raise ArgumentError, ~r/a step needs :agent_key/, fn ->
        chain([[name: "Draft"]])
      end

      assert_raise ArgumentError, ~r/a step needs :name/, fn ->
        chain([[agent_key: "notes:draft"]])
      end
    end

    test "a gate nobody implements" do
      assert_raise ArgumentError, ~r/gate this build does not know/, fn ->
        chain([[name: "Draft", agent_key: "notes:draft", gate: :two_approvals]])
      end
    end

    test "two steps with one name" do
      # `repair: %{step: "Draft"}` and every verification failure name a step.
      assert_raise ArgumentError, ~r/already has a step called "Draft"/, fn ->
        chain([
          [name: "Draft", agent_key: "notes:draft"],
          [name: "Draft", agent_key: "notes:other"]
        ])
      end
    end

    test "a chain with no key, or no steps" do
      assert_raise ArgumentError, ~r/has no key/, fn ->
        ChainBuilder.new()
        |> ChainBuilder.add_step(name: "Draft", agent_key: "notes:draft")
        |> ChainBuilder.build()
      end

      assert_raise ArgumentError, ~r/has no steps/, fn ->
        ChainBuilder.new() |> ChainBuilder.key("notes") |> ChainBuilder.build()
      end
    end
  end

  describe "the map front door" do
    test "a map goes through the same checks" do
      # Two ways in, one set of rules. A map that skipped them would make the
      # builder advice rather than a guarantee.
      assert_raise ArgumentError, ~r/does not know/, fn ->
        ChainBuilder.add_step(ChainBuilder.new(), %{
          "name" => "Draft",
          "agent_key" => "notes:draft",
          "verfy" => "plan"
        })
      end
    end

    test "and produces the same step as the keyword form" do
      from_map =
        ChainBuilder.new()
        |> ChainBuilder.key("notes")
        |> ChainBuilder.add_step(%{"name" => "Draft", "agent_key" => "notes:draft"})
        |> ChainBuilder.build()

      assert from_map == chain() |> ChainBuilder.build()
    end

    test "what build/1 returns survives a second pass unchanged" do
      # `import_chains/2` sends everything through here, including a map this
      # already built, so building has to be idempotent — a `follow_live` step
      # whose pin quietly became 1 on the way back through would be a different
      # chain than the one that was written.
      once =
        chain([[name: "Draft", agent_key: "notes:draft", follow_live: true]])
        |> ChainBuilder.build()

      twice =
        once["steps"]
        |> Enum.reduce(
          ChainBuilder.new() |> ChainBuilder.key("notes"),
          &ChainBuilder.add_step(&2, &1)
        )
        |> ChainBuilder.build()

      assert twice == once
    end
  end
end

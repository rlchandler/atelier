defmodule Atelier.ChainTest do
  @moduledoc """
  Building a chain's steps without writing the map shape.

  The functions are `Atelier.new_chain/2` and `Atelier.add_step/4`; what they
  return is an `Atelier.Chain`.

  The map shape is easy to get subtly wrong and the mistakes are silent: a
  misspelled option is a step with no verification, a repeated name makes
  `repair`'s `step:` ambiguous. What is defended here is that those raise, and
  that what comes out the other end is the shape everything else already takes.
  """

  use ExUnit.Case, async: true

  describe "building" do
    test "numbers the steps in the order they were written" do
      chain =
        "release"
        |> Atelier.new_chain(name: "Release notes")
        |> Atelier.add_step("Draft", "release:draft")
        |> Atelier.add_step("Review", "release:review")

      assert Enum.map(chain.steps, & &1["position"]) == [1, 2]
      assert Enum.map(chain.steps, & &1["name"]) == ["Draft", "Review"]
      assert chain.name == "Release notes"
    end

    test "names the chain after its key when nothing else is given" do
      assert Atelier.new_chain("release").name == "release"
    end

    test "pins to version 1, which is the version an import writes" do
      chain = "release" |> Atelier.new_chain() |> Atelier.add_step("Draft", "release:draft")

      assert [%{"agent_version" => 1}] = chain.steps
    end

    test "a step may follow live instead" do
      chain =
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft", follow_live: true)

      assert [%{"agent_version" => nil}] = chain.steps
    end

    test "an explicit pin wins over both" do
      chain =
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft", agent_version: 4)

      assert [%{"agent_version" => 4}] = chain.steps
    end

    test "carries the step settings the runner reads, as strings" do
      chain =
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft",
          gate: :approval,
          verify: "prose",
          handoff: :last_message,
          repair: %{max: 3, step: "Draft"},
          context: ["workdir"]
        )

      # Atoms are convenient to write and are not what the database holds, so
      # they are converted here rather than by whatever happens to store them.
      assert [step] = chain.steps
      assert step["gate"] == "approval"
      assert step["handoff"] == "last_message"
      assert step["verify"] == "prose"
      assert step["repair"] == %{"max" => 3, "step" => "Draft"}
      assert step["context"] == ["workdir"]
    end

    test "leaves out what was not asked for" do
      # A step carrying `"gate" => nil` reads as a step with a gate to anybody
      # scanning the JSON, and the runner has to know better.
      chain = "release" |> Atelier.new_chain() |> Atelier.add_step("Draft", "release:draft")

      refute Map.has_key?(hd(chain.steps), "gate")
      refute Map.has_key?(hd(chain.steps), "verify")
      refute Map.has_key?(hd(chain.steps), "repair")
    end

    test "builds from data, which is most of why it is not a macro" do
      steps = [{"Draft", "release:draft"}, {"Review", "release:review"}]

      chain =
        Enum.reduce(steps, Atelier.new_chain("release"), fn {name, key}, chain ->
          Atelier.add_step(chain, name, key)
        end)

      assert length(chain.steps) == 2
    end
  end

  describe "what it refuses" do
    test "an option this build does not know" do
      # The whole point. `verfy: "plan"` in a hand-written map is a step with no
      # verification and no complaint, found when a build ships something
      # nobody checked.
      assert_raise ArgumentError, ~r/does not know: :verfy/, fn ->
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft", verfy: "plan")
      end
    end

    test "a gate nobody implements" do
      assert_raise ArgumentError, ~r/gate this build does not know/, fn ->
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft", gate: :two_approvals)
      end
    end

    test "two steps with one name" do
      # `repair: %{step: "Draft"}` and every verification failure name a step.
      assert_raise ArgumentError, ~r/already has a step called "Draft"/, fn ->
        "release"
        |> Atelier.new_chain()
        |> Atelier.add_step("Draft", "release:draft")
        |> Atelier.add_step("Draft", "release:other")
      end
    end

    test "a chain with no key" do
      assert_raise ArgumentError, ~r/needs a key/, fn -> Atelier.new_chain("") end
    end
  end

  describe "to_map/1" do
    test "is the shape a bundle carries" do
      map =
        "release"
        |> Atelier.new_chain(name: "Release notes", description: "Writes them.")
        |> Atelier.add_step("Draft", "release:draft")
        |> Atelier.chain_to_map()

      assert map["key"] == "release"
      assert map["name"] == "Release notes"
      assert map["description"] == "Writes them."
      assert [%{"name" => "Draft"}] = map["steps"]
    end

    test "omits a description nobody gave" do
      map = "release" |> Atelier.new_chain() |> Atelier.chain_to_map()

      refute Map.has_key?(map, "description")
    end
  end
end

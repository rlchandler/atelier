defmodule Atelier.ChainsTest do
  @moduledoc """
  Chains, and the reason they version as a unit.

  Each step of a chain is an ordinary agent with its own versions. If steps
  floated to whatever their agents were currently running, "which combination did
  we ship" — the question asked after a bad run — would have no answer. So a
  chain version pins an agent version per step, and these defend that.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Definition
  alias Atelier.Seed

  setup do
    Seed.seed()
    :ok
  end

  defp chain_key, do: Seed.chain_key()
  defp first_step_key, do: "infra_build:generate-infrastructure-list"

  describe "the import" do
    test "records the chain's order, pinned to the agents it brought in" do
      version = Atelier.chain_version(chain_key())

      assert length(version.steps) == 5
      assert Enum.map(version.steps, & &1["position"]) == [1, 2, 3, 4, 5]
      assert Enum.all?(version.steps, &(&1["agent_version"] == 1))
      assert hd(version.steps)["agent_key"] == first_step_key()
    end

    test "importing again leaves the one chain alone" do
      before = Atelier.chain_version(chain_key())

      Seed.seed()

      assert Atelier.chain_version(chain_key()).id == before.id
      assert length(Atelier.chain_versions(chain_key())) == 1
    end
  end

  describe "pinning" do
    test "a step resolves to its pinned version, not the agent's newest" do
      agent = Atelier.agent(first_step_key())
      original = Atelier.published_definition(first_step_key())

      # Publish a newer version of the step's agent, and make it live.
      v2 =
        Atelier.Test.version(agent, %{original | system_prompt: "Rewritten."},
          status: "published"
        )

      Atelier.Test.make_live(agent, v2)

      Atelier.invalidate(first_step_key())

      # The agent moved; the chain did not.
      assert live = Atelier.published_definition(first_step_key())
      assert live.system_prompt == "Rewritten."

      {:ok, pinned} = Atelier.chain_step(chain_key(), first_step_key())
      assert pinned.system_prompt == original.system_prompt
    end

    test "and the runtime builds the step from the pinned version" do
      agent = Atelier.agent(first_step_key())
      original = Atelier.published_definition(first_step_key())

      v2 =
        Atelier.Test.version(agent, %{original | system_prompt: "Rewritten."},
          status: "published"
        )

      Atelier.Test.make_live(agent, v2)

      Atelier.invalidate(first_step_key())

      {:ok, built} = Atelier.build_agent(first_step_key(), chain: chain_key(), agent_id: "conv-1")

      assert built.base_system_prompt == original.system_prompt
      refute built.base_system_prompt == "Rewritten."
    end

    test "a step may opt into following live" do
      chain = Atelier.chain(chain_key())

      steps =
        Atelier.chain_version(chain_key()).steps
        |> Enum.map(fn step ->
          if step["agent_key"] == first_step_key(),
            do: Map.put(step, "follow_live", true),
            else: step
        end)

      {:ok, version} = Atelier.create_chain_version(chain, steps, status: "published")

      assert Enum.find(version.steps, &(&1["agent_key"] == first_step_key()))["agent_version"] ==
               nil
    end
  end

  describe "reordering" do
    test "produces a new version rather than editing in place" do
      chain = Atelier.chain(chain_key())
      original = Atelier.chain_version(chain_key())

      [a, b | rest] = Enum.map(original.steps, & &1["agent_key"])
      {:ok, reordered} = Atelier.reorder_chain(chain, [b, a | rest])

      assert reordered.version == original.version + 1
      assert Enum.map(reordered.steps, & &1["agent_key"]) == [b, a | rest]
      assert Enum.map(reordered.steps, & &1["position"]) == [1, 2, 3, 4, 5]

      # The original is untouched — it is what shipped.
      assert Atelier.chain_version(chain_key()).content_hash == original.content_hash
    end

    test "keeps each step's pin through the move" do
      chain = Atelier.chain(chain_key())
      [a, b | rest] = Enum.map(Atelier.chain_version(chain_key()).steps, & &1["agent_key"])

      {:ok, reordered} = Atelier.reorder_chain(chain, [b, a | rest])

      assert Enum.all?(reordered.steps, &(&1["agent_version"] == 1))
    end

    test "refuses an order naming a step the chain does not have" do
      chain = Atelier.chain(chain_key())

      assert {:error, {:unknown_steps, ["nope"]}} = Atelier.reorder_chain(chain, ["nope"])
    end
  end

  describe "validation" do
    test "a chain needs at least one step" do
      chain = Atelier.chain(chain_key())

      assert {:error, changeset} = Atelier.create_chain_version(chain, [])
      assert "a chain needs at least one step" in errors_on(changeset).steps
    end

    test "every step must name an agent" do
      chain = Atelier.chain(chain_key())

      assert {:error, changeset} =
               Atelier.create_chain_version(chain, [%{"name" => "orphan"}])

      assert "every step must name an agent" in errors_on(changeset).steps
    end
  end

  describe "content hash" do
    test "changes when the order changes, because the order is what a chain is" do
      chain = Atelier.chain(chain_key())
      original = Atelier.chain_version(chain_key())
      [a, b | rest] = Enum.map(original.steps, & &1["agent_key"])

      {:ok, reordered} = Atelier.reorder_chain(chain, [b, a | rest])

      refute reordered.content_hash == original.content_hash
    end
  end

  describe "falling through" do
    test "an unadopted chain resolves the step from the agent's live definition" do
      assert {:error, :not_found} = Atelier.chain_step("no_such_chain", first_step_key())

      definition = Atelier.definition(first_step_key(), chain: "no_such_chain")
      assert %Definition{} = definition
      assert definition.system_prompt != ""
    end
  end
end

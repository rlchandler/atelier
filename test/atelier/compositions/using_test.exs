defmodule Atelier.Compositions.UsingTest do
  @moduledoc """
  Which compositions an agent is in, read from the other side: an agent's page
  says where it runs, so changing its prompt doesn't surprise a composition
  nobody looked at.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Compositions
  alias Atelier.Patterns.Chain.Steps
  alias Atelier.Test.Seed

  @author Atelier.actor("ryan", permissions: [:view, :draft])

  setup do
    Seed.seed()
    :ok
  end

  test "an agent in a live composition: the nodes that run it, and their pins" do
    agent_key = Seed.infra_build_key("Cost Estimator")

    assert [%{composition: composition, live: [node], draft: []}] = Compositions.using(agent_key)
    assert composition.key == Seed.composition_key()
    assert node.label == "Cost Estimator"
    assert is_integer(node.agent_version)
  end

  test "an agent only a draft names is listed, with no live nodes" do
    authored =
      []
      |> Steps.add(Seed.conversation_key(), "Outline")
      |> Steps.add(Seed.conversation_key(), "Draft")

    {:ok, _composition, _draft} =
      Compositions.author(
        %{key: "release_notes", name: "Release notes", pattern: "chain", authored: authored},
        @author
      )

    assert [%{composition: %{key: "release_notes"}, live: [], draft: nodes}] =
             Compositions.using(Seed.conversation_key())

    assert Enum.map(nodes, & &1.label) == ["Outline", "Draft"]

    by_agent = Compositions.keys_by_agent()
    assert by_agent[Seed.conversation_key()] == ["release_notes"]
    assert by_agent[Seed.infra_build_key("Run Plan")] == [Seed.composition_key()]
  end

  test "an agent in no composition" do
    assert Compositions.using("not-in-any") == []
    refute Map.has_key?(Compositions.keys_by_agent(), "not-in-any")
  end
end

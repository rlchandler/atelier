defmodule Atelier.Assistant.CompositionSurfaceTest do
  @moduledoc """
  The assistant on a composition's page.

  Its four tools edit the draft through the pattern, so the assistant knows
  add, remove, move and settings — and nothing about what a chain is. The line
  it may not cross is the same one a person's screen may not: every edit lands
  in the draft, and publishing is a change request somebody else approves.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Assistant.Surfaces.Composition, as: Surface
  alias Atelier.Compositions
  alias Atelier.Test.Seed

  @ryan Atelier.actor("ryan", permissions: [:view, :draft])
  @onlooker Atelier.actor("kim", permissions: [:view])

  setup do
    Seed.seed()
    composition = Compositions.get(Seed.composition_key())
    %{composition: composition}
  end

  defp env(composition, actor),
    do: %{assigns: %{composition: composition, key: composition.key}, actor: actor}

  defp tool(name) do
    Enum.find(Surface.tools(%{}), &(&1.name == name)) ||
      flunk("no #{name} tool on the composition surface")
  end

  defp nodes do
    Compositions.get(Seed.composition_key())
    |> Compositions.draft()
    |> Compositions.authored()
  end

  test "the context names the live nodes, the draft, and how a change ships", %{
    composition: composition
  } do
    version = Compositions.active_version(composition.key)

    context =
      Surface.context(%{
        key: composition.key,
        composition: composition,
        version: version,
        draft: nil
      })

    assert context =~ composition.key
    assert context =~ "chain"
    assert context =~ "infra_build:terraform-generator"
    assert context =~ "Nothing here publishes"
  end

  test "adding a node lands in the draft and leaves the live version alone", %{
    composition: composition
  } do
    live_before = Compositions.active_version(composition.key)

    assert {:ok, message, reload: true} =
             tool("add_node").run.(
               %{"agent_key" => Seed.conversation_key(), "label" => "Summarise"},
               env(composition, @ryan)
             )

    assert message =~ "open a change request"
    assert List.last(nodes())["label"] == "Summarise"
    assert Compositions.active_version(composition.key).id == live_before.id
  end

  test "moving a node keeps its id", %{composition: composition} do
    [first, second | _] = Compositions.authored(Compositions.active_version(composition.key))

    assert {:ok, _message, reload: true} =
             tool("move_node").run.(
               %{"position" => 2, "direction" => "up"},
               env(composition, @ryan)
             )

    assert Enum.map(Enum.take(nodes(), 2), & &1["id"]) == [second["id"], first["id"]]
  end

  test "settings go through the pattern, so a chain's own keys land", %{
    composition: composition
  } do
    assert {:ok, _message, reload: true} =
             tool("set_node_settings").run.(
               %{"position" => 1, "settings" => %{"gate" => "approval", "repair_max" => "2"}},
               env(composition, @ryan)
             )

    [first | _] = nodes()
    assert first["gate"] == "approval"
    assert first["repair"] == %{"max" => 2}
  end

  test "a viewer's edit is refused before it reaches the draft", %{composition: composition} do
    assert {:error, message} =
             tool("add_node").run.(
               %{"agent_key" => Seed.conversation_key()},
               env(composition, @onlooker)
             )

    assert message =~ "forbidden"
    assert is_nil(Compositions.draft(Compositions.get(composition.key)))
  end

  test "every tool writes, and none of them publishes" do
    tools = Surface.tools(%{})

    assert Enum.map(tools, & &1.name) |> Enum.sort() ==
             ~w(add_node move_node remove_node set_node_settings)

    assert Enum.all?(tools, &(&1.kind == :write))
  end
end

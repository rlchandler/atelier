defmodule Atelier.MigrationUpdateTest do
  @moduledoc """
  A migration can change a published definition the same way in every
  environment, and the change is a real version with a real changelog.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Migration
  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "writes a published version on top of the live one and makes it live" do
    key = Seed.conversation_key()
    before = Atelier.definition(key)
    live_before = Atelier.published_version(key)

    assert [{^key, n}] =
             Migration.update_definitions(
               [{key, %{model: %{"provider" => "anthropic", "model" => "claude-sonnet-4-6"}}}],
               changelog: "Moved to Sonnet"
             )

    assert n == live_before.version + 1

    after_ = Atelier.definition(key)
    assert after_.model == %{"provider" => "anthropic", "model" => "claude-sonnet-4-6"}
    assert after_.system_prompt == before.system_prompt

    version = Atelier.published_version(key)
    assert version.version == n
    assert version.status == "published"
    assert version.origin == "migration"
    assert version.changelog == "Moved to Sonnet"
    assert version.parent_version_id == live_before.id
  end

  test "an agent the database does not have raises rather than being skipped" do
    assert_raise ArgumentError, ~r/no agent "ghost"/, fn ->
      Migration.update_definitions([{"ghost", %{model: %{}}}])
    end
  end
end

defmodule Atelier.MigrationRepinTest do
  @moduledoc "A migration can republish a composition against its agents' current versions."

  use Atelier.Test.DataCase, async: false

  alias Atelier.Migration
  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "pins every node to the live version, and the composition resolves the new one" do
    key = Seed.infra_build_key("Terraform Generator")
    before = nodes_of(Atelier.composition_version(Seed.composition_key()))
    before_version = Atelier.composition_version(Seed.composition_key())
    assert Enum.all?(before, &(&1["agent_version"] == 1))

    Migration.update_definitions([{key, %{model: %{"provider" => "grok", "model" => "grok-3"}}}])
    # Not yet: the composition still pins version 1.
    assert Atelier.definition(key, composition: Seed.composition_key()).model["model"] ==
             "grok-4.3"

    assert [{"infra_build", n}] =
             Migration.repin_compositions([Seed.composition_key()], changelog: "Re-pinned")

    assert n == before_version.version + 1

    after_ = Atelier.composition_version(Seed.composition_key())
    assert after_.status == "published"
    assert after_.changelog == "Re-pinned"
    assert Enum.map(nodes_of(after_), & &1["id"]) == Enum.map(before, & &1["id"])

    pins = Map.new(nodes_of(after_), &{&1["agent_key"], &1["agent_version"]})
    assert pins[key] == 2
    assert Enum.all?(Map.delete(pins, key), fn {_k, v} -> v == 1 end)

    assert Atelier.definition(key, composition: Seed.composition_key()).model["model"] == "grok-3"
  end

  test "follow_live: every node follows its agent's live version, with no re-pin after" do
    key = Seed.infra_build_key("Terraform Generator")

    assert [{"infra_build", _n}] =
             Migration.repin_compositions([Seed.composition_key()], follow_live: true)

    nodes = nodes_of(Atelier.composition_version(Seed.composition_key()))
    assert Enum.all?(nodes, &(&1["follow_live"] == true and &1["agent_version"] == nil))

    Migration.update_definitions([{key, %{model: %{"provider" => "grok", "model" => "grok-3"}}}])
    assert Atelier.definition(key, composition: Seed.composition_key()).model["model"] == "grok-3"

    # A plain re-pin keeps them following.
    Migration.repin_compositions([Seed.composition_key()])
    nodes = nodes_of(Atelier.composition_version(Seed.composition_key()))
    assert Enum.all?(nodes, &(&1["follow_live"] == true and &1["agent_version"] == nil))
  end

  test "an unknown composition raises" do
    assert_raise ArgumentError, ~r/no composition "ghost"/, fn ->
      Migration.repin_compositions(["ghost"])
    end
  end

  defp nodes_of(version), do: Atelier.Compositions.Topology.nodes(version.topology)

  describe "a version target from before the squash" do
    # Twenty-four versions became one, and a host that migrated one version per
    # file — which is what the docs asked for — has two dozen migrations calling
    # `to: 2` through `to: 24`. On a fresh database every one of them raised
    # `FunctionClauseError` from `module_for/1`, so the squash made the library
    # uninstallable for every existing host.
    test "is answered by the version that folded it in" do
      assert Atelier.Migration.up(version: 1) == :ok
      assert Atelier.Migration.up(version: 12) == :ok
      assert Atelier.Migration.up(version: 24) == :ok

      assert Atelier.migrated_version() == Atelier.current_migration_version()
    end

    test "a version that never existed says so" do
      assert_raise ArgumentError, ~r/has no schema version 27/, fn ->
        Atelier.Migration.up(version: 27)
      end

      assert_raise ArgumentError, ~r/has no schema version/, fn ->
        Atelier.Migration.up(version: 0)
      end
    end
  end
end

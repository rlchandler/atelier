defmodule Atelier.MigrationUpdateTest do
  @moduledoc """
  A migration can change a published definition the same way in every
  environment, and the change is a real version with a real changelog.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Migration
  alias Atelier.Seed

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
  @moduledoc "A migration can republish a chain against its agents' current versions."

  use Atelier.DataCase, async: false

  alias Atelier.Migration
  alias Atelier.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "pins every step to the live version, and the chain resolves the new one" do
    key = Seed.infra_build_key("Terraform Generator")
    before = Atelier.chain_version(Seed.chain_key())
    assert Enum.all?(before.steps, &(&1["agent_version"] == 1))

    Migration.update_definitions([{key, %{model: %{"provider" => "grok", "model" => "grok-3"}}}])
    # Not yet: the chain still pins version 1.
    assert Atelier.definition(key, chain: Seed.chain_key()).model["model"] == "grok-4.3"

    assert [{"infra_build", n}] =
             Migration.repin_chains([Seed.chain_key()], changelog: "Re-pinned")

    assert n == before.version + 1

    after_ = Atelier.chain_version(Seed.chain_key())
    assert after_.status == "published"
    assert after_.changelog == "Re-pinned"
    assert Enum.map(after_.steps, & &1["name"]) == Enum.map(before.steps, & &1["name"])

    pins = Map.new(after_.steps, &{&1["agent_key"], &1["agent_version"]})
    assert pins[key] == 2
    assert Enum.all?(Map.delete(pins, key), fn {_k, v} -> v == 1 end)

    assert Atelier.definition(key, chain: Seed.chain_key()).model["model"] == "grok-3"
  end

  test "an unknown chain raises" do
    assert_raise ArgumentError, ~r/no chain "ghost"/, fn -> Migration.repin_chains(["ghost"]) end
  end
end

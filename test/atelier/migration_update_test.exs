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

defmodule Atelier.AuthorizationTest do
  @moduledoc """
  Who may write what.

  Publishing and drafting were guarded from the start; the regression library was
  not. `Tools.upsert/1`, `Fixtures.*`, `Tests.*` and `Runs.review/2` took no
  actor at all, so a viewer who reached the screen could author the cases that
  decide whether a change may publish, rewrite the fixtures a published agent is
  tested against, and retire the case that was about to block a release.

  Every one of them takes an actor now and refuses `:forbidden` without `:draft`.
  The refusal is a value rather than a raise, because a screen has to be able to
  say no without crashing the LiveView that asked.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test, as: T

  setup do
    T.install_stub_runtime()
    Atelier.Test.Seed.seed()

    agent = Atelier.agent("conversation")
    input = %{"messages" => [%{"role" => "user", "content" => "hi"}]}
    fixture = T.fixture("conversation", name: "a question", input: input)

    {:ok, agent: agent, fixture: fixture, viewer: T.viewer(), author: T.author()}
  end

  describe "a viewer" do
    test "may not author a tool contract", %{viewer: viewer} do
      assert {:error, :forbidden} =
               Atelier.upsert_tool(
                 %{
                   name: "read_file",
                   description: "Reads a file",
                   arguments: %{"type" => "object", "properties" => %{}},
                   side_effects: "read_only"
                 },
                 viewer
               )
    end

    test "may not write a fixture", %{agent: agent, fixture: fixture, viewer: viewer} do
      input = %{"messages" => [%{"role" => "user", "content" => "hi"}]}

      assert {:error, :forbidden} =
               Atelier.create_fixture(
                 %{agent_id: agent.id, name: "mine", input: input},
                 viewer
               )

      assert {:error, :forbidden} = Atelier.update_fixture(fixture, %{name: "renamed"}, viewer)
      assert {:error, :forbidden} = Atelier.delete_fixture(fixture, viewer)
    end

    test "may not author, edit or retire a case", %{
      agent: agent,
      fixture: fixture,
      viewer: viewer,
      author: author
    } do
      attrs = %{
        agent_id: agent.id,
        name: "says hello",
        fixture_id: fixture.id,
        assertions: [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "hi"}}]
      }

      assert {:error, :forbidden} = Atelier.create_test_case(attrs, viewer)

      {:ok, test_case} = Atelier.create_test_case(attrs, author)

      assert {:error, :forbidden} =
               Atelier.update_test_case(test_case, %{required: false}, viewer)

      assert {:error, :forbidden} = Atelier.retire_test_case(test_case, "no longer true", viewer)
      assert {:error, :forbidden} = Atelier.quarantine_test_case(test_case, "flaky", viewer)
      assert {:error, :forbidden} = Atelier.release_from_quarantine(test_case, viewer)
    end

    test "may not rate a run", %{agent: agent, fixture: fixture, viewer: viewer} do
      definition = Atelier.published_definition(agent.key)
      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      assert {:error, :forbidden} = Atelier.review(run, %{rating: 5, notes: "good"}, viewer)
    end

    test "leaves nothing behind when refused", %{fixture: fixture, viewer: viewer} do
      before = Atelier.fixture(fixture.id)

      assert {:error, :forbidden} = Atelier.update_fixture(fixture, %{name: "renamed"}, viewer)

      assert Atelier.fixture(fixture.id).name == before.name
    end
  end

  describe "an author" do
    test "may do all of it", %{agent: agent, fixture: fixture, author: author} do
      assert {:ok, _} = Atelier.update_fixture(fixture, %{name: "renamed"}, author)

      assert {:ok, test_case} =
               Atelier.create_test_case(
                 %{
                   agent_id: agent.id,
                   name: "says hello",
                   fixture_id: fixture.id,
                   assertions: [
                     %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "hi"}}
                   ]
                 },
                 author
               )

      assert {:ok, _} = Atelier.retire_test_case(test_case, "done with it", author)
    end
  end

  describe "the library itself" do
    test "authors as a system actor, and cannot ship", %{} do
      # The quarantine sweep has no person behind it. It writes as
      # `Actor.system/0` rather than through a path with no actor, which is how
      # an authorization check becomes optional.
      actor = Atelier.Actor.system()

      assert Atelier.Actor.can?(actor, :draft)
      refute Atelier.Actor.can?(actor, :publish)
      refute Atelier.Actor.identified?(actor)
    end
  end
end

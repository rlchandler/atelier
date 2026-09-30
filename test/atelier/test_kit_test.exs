defmodule Atelier.TestKitTest do
  @moduledoc """
  The shipped testing kit, exercised.

  `Atelier.Test` is a public part of this package: a host's suite uses it to
  arrange state and assert what a run did. Five of its helpers were broken for
  as long as they existed, in ways only a caller would find, and none of them
  had one — which is exactly the situation a library whose premise is "test it
  before you publish it" should not be in.

  So the ones that arrange state are checked against what they claim to arrange,
  and the ones that assert are checked both ways: that they pass what should
  pass and fail what should fail.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test, as: T
  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    T.install_stub_runtime()
    :ok
  end

  describe "force_publish/2" do
    test "leaves a definition actually live" do
      # It created a *draft*, activated it against the agent's key where an id
      # was wanted, and never set `active_version_id` — so "force publish" left
      # nothing published and the live definition did not move.
      key = Seed.conversation_key()
      before = Atelier.published_definition(key)

      wanted = %{before | system_prompt: "forced into production"}
      assert %Atelier.Definition{} = T.force_publish(key, wanted)

      live = Atelier.published_definition(key)
      assert live.system_prompt == "forced into production"

      agent = Atelier.agent(key)
      assert agent.active_version_id
      assert Atelier.version(key, Atelier.versions(key) |> length()).status == "published"
    end
  end

  describe "approve_and_publish/2" do
    test "publishes, and the next read sees it" do
      # It invalidated the cache by the agent's id where the cache is keyed by
      # its key, so the entry the publish had just made stale stayed — and the
      # read after a publish returned the version before it.
      key = Seed.conversation_key()
      agent = Atelier.agent(key)
      author = T.author()

      # `draft_with/3` is the kit's own arrange step, which is the point: the
      # helpers are used together or they are used by nobody.
      agent = T.draft_with(agent.key, author, %{system_prompt: "reviewed and shipped"})
      {:ok, cr} = Atelier.propose(agent, author, %{title: "A change"})

      assert {:ok, published} = T.approve_and_publish(cr)
      assert published.status == "published"

      assert Atelier.definition(key).system_prompt == "reviewed and shipped"
    end
  end

  describe "the run assertions" do
    setup do
      run =
        T.run_stub(
          interactions: [
            %{"tool_calls" => [%{"name" => "code_scan"}]},
            %{"tool_calls" => []}
          ]
        )

      {:ok, run: run}
    end

    test "read the interactions where they actually are", %{run: run} do
      # All three read `run.interactions`, which is not a field — they were
      # looking at an empty list every time, so `assert_calls_tool` could never
      # pass and `refute_calls_tool` could never fail.
      assert T.assert_calls_tool(run, "code_scan") == run
      assert T.refute_calls_tool(run, "run_opentofu") == run
      assert T.assert_turns_at_most(run, 2) == run
    end

    test "fail when they should", %{run: run} do
      assert_raise ExUnit.AssertionError, fn -> T.assert_calls_tool(run, "run_opentofu") end
      assert_raise ExUnit.AssertionError, fn -> T.refute_calls_tool(run, "code_scan") end
      assert_raise ExUnit.AssertionError, fn -> T.assert_turns_at_most(run, 1) end
    end
  end

  describe "refute_publishable/2" do
    test "names the blockers, and refuses a request that is publishable" do
      key = Seed.conversation_key()
      agent = Atelier.agent(key)
      author = T.author()

      agent = T.draft_with(agent.key, author, %{system_prompt: "changed"})
      {:ok, cr} = Atelier.propose(agent, author, %{title: "A change"})

      # Unapproved, so it is blocked — and it hands back the blockers, which is
      # what "and why" in its docstring means.
      assert :not_approved in T.refute_publishable(cr)
      assert T.refute_publishable(cr, [:not_approved])

      {:ok, approved} = Atelier.approve(cr, T.reviewer())

      assert_raise ExUnit.AssertionError, fn -> T.refute_publishable(approved) end
    end
  end

  describe "fixture/2" do
    test "resolves the agent key it is given" do
      # It wrote the key into `agent_id`, so every fixture it made belonged to no
      # agent and every case built on one reported `not_evaluated` forever.
      key = Seed.conversation_key()

      fixture =
        T.fixture(key,
          name: "asks a question",
          input: %{"messages" => [%{"role" => "user", "content" => "how?"}]}
        )

      assert fixture.agent_id == Atelier.agent(key).id
      assert fixture in Atelier.fixtures(Atelier.Subject.agent(Atelier.agent(key)))
    end
  end
end

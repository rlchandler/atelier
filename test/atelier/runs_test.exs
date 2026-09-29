defmodule Atelier.RunsTest do
  @moduledoc """
  M2's loop: open a draft, edit it, run it against an input, compare, iterate.

  The claim these have to defend is that running a draft cannot cause anything to
  happen. A test run assembles a request and sends it to a chat model; it does
  not execute tools, and it does not touch application state.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed

  @ryan Atelier.actor("ryan", permissions: [:view, :draft])
  @sam Atelier.actor("sam", permissions: [:view, :draft])
  @onlooker Atelier.actor("kim", permissions: [:view])

  setup do
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    agent = Atelier.agent(Seed.conversation_key())
    definition = Atelier.published_definition(agent.key)

    {:ok, fixture} =
      Atelier.create_fixture(
        %{
          agent_id: agent.id,
          name: "asks about deploys",
          input: %{"messages" => [%{"role" => "user", "content" => "how do I deploy?"}]}
        },
        Atelier.Test.author()
      )

    %{agent: agent, definition: definition, fixture: fixture}
  end

  describe "drafts" do
    test "open from the live version and carry its definition", %{agent: agent, definition: live} do
      {:ok, draft} = Atelier.open_draft(agent, @ryan)

      assert draft.status == "draft"
      assert draft.content_hash == Atelier.content_hash(live)
    end

    test "a second editor is told who holds it rather than silently colliding", %{agent: agent} do
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent(agent.key)

      assert {:error, {:held_by, "ryan"}} = Atelier.open_draft(agent, @sam)
    end

    test "and can take over deliberately, because a stuck draft is worse", %{agent: agent} do
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent(agent.key)

      assert {:ok, _draft} = Atelier.open_draft(agent, @sam, take_over: true)
      assert Atelier.agent(agent.key).draft_held_by == "sam"
    end

    test "editing a draft changes its definition and hash", %{agent: agent, definition: live} do
      {:ok, draft} = Atelier.open_draft(agent, @ryan)
      edited = %{live | system_prompt: "You are terse."}

      {:ok, draft} = Atelier.save_draft(draft, edited, @ryan)

      assert draft.content_hash == Atelier.content_hash(edited)
      refute draft.content_hash == Atelier.content_hash(live)
    end

    test "a published version refuses to be edited in place", %{agent: agent, definition: live} do
      published = Atelier.version(agent.key, 1)

      assert {:error, {:not_a_draft, "published"}} =
               Atelier.save_draft(published, live, @ryan)
    end

    test "discarding leaves the live version untouched", %{agent: agent, definition: live} do
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent(agent.key)

      {:ok, agent} = Atelier.discard_draft(agent, @ryan)

      assert agent.draft_version_id == nil
      assert still_live = Atelier.published_definition(agent.key)
      assert Atelier.content_hash(still_live) == Atelier.content_hash(live)
    end
  end

  describe "running a draft" do
    test "records the response, latency, and tokens", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      assert run.status == "completed"
      assert run.response["content"] == "stub response"
      assert run.latency_ms == 12
      assert run.token_usage["input"] == 10
      assert run.fixture_id == fixture.id
    end

    test "freezes the definition hash onto the run", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      assert run.definition_hash == Atelier.content_hash(definition)
    end

    test "sends the fixture's messages", %{agent: agent, definition: definition, fixture: fixture} do
      {:ok, _run} = Atelier.run(agent.id, definition, fixture)

      assert_received {:replay_request, request}
      assert request["messages"] == [%{"role" => "user", "content" => "how do I deploy?"}]
      assert request["system"] =~ "DevOps AI assistant"
    end

    test "re-running an unchanged definition appends a sibling sample", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      assert first.label == "run"
      assert second.label == "sample 2"
      assert Enum.map(Atelier.siblings(second), & &1.id) == [first.id]
    end

    test "a failure to build the request is recorded, not discarded", %{
      agent: agent,
      fixture: fixture
    } do
      needs_context =
        Atelier.new_definition!(%{
          agent_key: "x",
          system_prompt: "Hello {{name}}",
          context_variables: [%{"name" => "name", "required" => true}],
          model: %{"provider" => "grok", "model" => "grok-3"}
        })

      {:ok, run} = Atelier.run(agent.id, needs_context, fixture)

      assert run.status == "error"
      assert run.error =~ "missing_required_context"
    end

    test "a provider error is recorded against the run", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      Atelier.Test.install_stub_runtime(result: {:error, :replay_disabled})

      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      assert run.status == "error"
      assert run.error =~ "replay_disabled"
    end
  end

  describe "no tool is ever executed" do
    test "tools reach the provider as schemas, never as callables", %{
      agent: agent,
      definition: definition
    } do
      {:ok, fixture} =
        Atelier.create_fixture(
          %{
            agent_id: agent.id,
            name: "offers a dangerous tool",
            input: %{
              "messages" => [%{"role" => "user", "content" => "apply it"}],
              "tools" => [
                %{
                  "name" => "run_opentofu",
                  "description" => "applies infrastructure",
                  "parameters_schema" => %{"type" => "object"}
                }
              ]
            }
          },
          Atelier.Test.author()
        )

      {:ok, _run} = Atelier.run(agent.id, definition, fixture)

      assert_received {:replay_request, request}
      [tool] = request["tools"]

      # The request that reaches the provider layer carries a schema and nothing
      # callable — there is no field it could put a function in.
      assert tool["name"] == "run_opentofu"
      refute Map.has_key?(tool, "function")
      assert Enum.all?(Map.values(tool), &(not is_function(&1)))
    end

    # What a captured request rebuilds *into* is the adapter's shape, so that
    # assertion lives with the adapter — see `Atelier.Sagents.RebuildTest`.
    # What belongs here is that this package refuses to guess: with no adapter
    # that can rebuild one, the answer is empty rather than invented.
    test "rebuilding a captured request is the adapter's, and says so when there is none" do
      request = %{"provider" => "grok", "model" => "grok-3", "messages" => []}

      previous = Application.get_env(:atelier, :runtime)
      Application.delete_env(:atelier, :runtime)
      on_exit(fn -> Application.put_env(:atelier, :runtime, previous) end)

      assert Atelier.Test.rebuild_request(request) == {[], []}
    end
  end

  describe "batch runs" do
    test "one definition across several fixtures", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, other} =
        Atelier.create_fixture(
          %{
            agent_id: agent.id,
            name: "asks about rollbacks",
            input: %{"messages" => [%{"role" => "user", "content" => "how do I roll back?"}]}
          },
          Atelier.Test.author()
        )

      runs = Atelier.batch(agent.id, definition, [fixture, other])

      assert length(runs) == 2
      assert Enum.map(runs, & &1.fixture_id) |> Enum.sort() == Enum.sort([fixture.id, other.id])
    end

    test "one fixture across several models", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      for model <- [
            %{"provider" => "grok", "model" => "grok-3"},
            %{"provider" => "anthropic", "model" => "claude-sonnet-4-6"}
          ] do
        {:ok, _run} = Atelier.run(agent.id, definition, fixture, model: model)
      end

      models =
        Atelier.runs(agent.id)
        |> Enum.map(& &1.request["model"])
        |> Enum.sort()

      assert models == ["claude-sonnet-4-6", "grok-3"]
    end
  end

  describe "review and comparison" do
    test "a rating never touches the request or response", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run(agent.id, definition, fixture)

      {:ok, reviewed} =
        Atelier.review(
          run,
          %{rating: 4, notes: "close", response: %{"content" => "x"}},
          Atelier.Test.author()
        )

      assert reviewed.rating == 4
      assert reviewed.response["content"] == "stub response"
    end

    test "the diff explains what an edit actually changed", %{definition: definition} do
      edited = %{definition | system_prompt: "You are terse.", tools: ["search"]}

      diff = Atelier.definition_diff(definition, edited)

      assert "system_prompt" in diff["changed"]
      assert "tools" in diff["changed"]
      assert diff["tools"]["added"] == ["search"]
    end
  end

  describe "forking" do
    test "preserves the parent and hangs the new attempt off it", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, parent} = Atelier.run(agent.id, definition, fixture)
      edited = %{definition | system_prompt: "You are terse."}

      {:ok, child} = Atelier.fork(parent, edited)

      assert child.parent_run_id == parent.id
      assert child.definition_hash == Atelier.content_hash(edited)
      assert Enum.map(Atelier.children(parent), & &1.id) == [child.id]

      # The parent is untouched — a rejected branch stays readable.
      assert Atelier.run(parent.id).definition_hash == Atelier.content_hash(definition)
    end

    test "reuses the parent's input so only the definition varies", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, parent} = Atelier.run(agent.id, definition, fixture)
      {:ok, child} = Atelier.fork(parent, definition)

      assert child.fixture_id == fixture.id
      assert child.request["messages"] == parent.request["messages"]
    end
  end

  describe "comparing two runs" do
    test "says when a pair is a spread of samples rather than a change", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      comparison = Atelier.compare(first, second)

      assert comparison["same_definition"]
      assert comparison["same_fixture"]
      assert comparison["request"] == []
    end

    test "names the request fields that differ", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      {:ok, first} = Atelier.run(agent.id, definition, fixture)
      {:ok, second} = Atelier.run(agent.id, %{definition | system_prompt: "Terse."}, fixture)

      comparison = Atelier.compare(first, second)

      refute comparison["same_definition"]
      assert Enum.map(comparison["request"], & &1["key"]) == ["system"]
    end

    test "diffs the responses line by line", %{
      agent: agent,
      definition: definition,
      fixture: fixture
    } do
      Atelier.Test.install_stub_runtime(content: "line one\nline two")
      {:ok, first} = Atelier.run(agent.id, definition, fixture)

      Atelier.Test.install_stub_runtime(content: "line one\nline three")
      {:ok, second} = Atelier.run(agent.id, definition, fixture)

      comparison = Atelier.compare(first, second)

      assert {:eq, "line one"} in comparison["response"]
      assert {:del, "line two"} in comparison["response"]
      assert {:ins, "line three"} in comparison["response"]
      assert comparison["response_summary"] == %{added: 1, removed: 1}
    end
  end

  describe "fixtures from a captured interaction" do
    test "keep the question and deliberately drop the recorded answer", %{agent: agent} do
      interaction = %{
        "messages" => [%{"role" => "user", "content" => "why did the deploy fail?"}],
        "tools" => []
      }

      {:ok, fixture} =
        Atelier.fixture_from_interaction(interaction, Atelier.Test.author(),
          agent_id: agent.id,
          name: "from a real trace",
          source_ref: %{"trace_id" => "abc", "event_id" => "def"}
        )

      assert fixture.source == "trace"
      assert fixture.source_ref["trace_id"] == "abc"
      assert fixture.input["messages"] == interaction["messages"]
      refute Map.has_key?(fixture.input, "response")
    end

    test "a fixture with no messages is refused", %{agent: agent} do
      assert {:error, changeset} =
               Atelier.create_fixture(
                 %{agent_id: agent.id, name: "empty", input: %{}},
                 Atelier.Test.author()
               )

      assert "must contain at least one message" in errors_on(changeset).input
    end
  end

  # The hole this closes: `/observability` was gated by a shared secret, which
  # authenticates a request rather than a person, so anybody holding the token
  # arrived as `Actor.anonymous()` — `[:view]` only — and could still open, edit,
  # take over, and discard drafts on any agent. Every check in the library was on
  # the *publishing* half of the pipeline; the editing half had none.
  #
  # Enforced here rather than only in the router, because a permission that lives
  # in a route stops being true the moment somebody mounts the library elsewhere.
  describe "editing takes the draft permission" do
    setup do
      agent = Atelier.agent(Seed.conversation_key())
      %{agent: agent}
    end

    test "a viewer cannot open one", %{agent: agent} do
      assert {:error, :forbidden} = Atelier.open_draft(agent, @onlooker)

      # Refused, not silently created.
      assert Atelier.draft(Atelier.agent(agent.key)) == nil
    end

    test "a viewer cannot take over somebody else's", %{agent: agent} do
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent(agent.key)

      assert {:error, :forbidden} = Atelier.open_draft(agent, @onlooker, take_over: true)
      assert Atelier.draft_holder(Atelier.agent(agent.key)).by == "ryan"
    end

    test "a viewer cannot save into one", %{agent: agent} do
      {:ok, draft} = Atelier.open_draft(agent, @ryan)
      live = Atelier.published_definition(agent.key)

      assert {:error, :forbidden} =
               Atelier.save_draft(draft, %{live | system_prompt: "Mine now."}, @onlooker)

      assert Atelier.draft(Atelier.agent(agent.key)).definition["system_prompt"] ==
               live.system_prompt
    end

    test "a viewer cannot discard one", %{agent: agent} do
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent(agent.key)

      assert {:error, :forbidden} = Atelier.discard_draft(agent, @onlooker)
      refute Atelier.draft(Atelier.agent(agent.key)) == nil
    end

    test "an anonymous request is exactly a viewer", %{agent: agent} do
      assert {:error, :forbidden} = Atelier.open_draft(agent, Atelier.anonymous_actor())
    end
  end

  # The bug this closes: `Request.build/3` read tools from the fixture and never
  # looked at the definition, so toggling a tool on an agent changed nothing
  # about any run, and a fixture that named none ran an agent with none. The
  # screen that configures tool selection had no effect on the screen that
  # tests it.
  describe "the tools a run offers" do
    setup do
      agent = Atelier.agent(Seed.conversation_key())
      live = Atelier.published_definition(agent.key)
      %{agent: agent, live: live}
    end

    defp request_for(definition, input \\ %{"messages" => []}) do
      {:ok, request} = Atelier.request(definition, input)
      request
    end

    test "come from the definition, not from the fixture", %{live: live} do
      request = request_for(%{live | tools: ["code_scan"]})

      assert [%{"name" => "code_scan"}] = request["tools"]
    end

    test "carry the key the replay path actually deserialises", %{live: live} do
      # `parameters_schema`, not `input_schema`. The two names disagreeing is how
      # a tool reaches the model with no parameters at all.
      [tool] = request_for(%{live | tools: ["code_scan"]})["tools"]

      assert tool["parameters_schema"]["properties"]["path"]
      refute Map.has_key?(tool, "input_schema")
    end

    test "an agent naming no tools offers none", %{live: live} do
      assert request_for(%{live | tools: []})["tools"] == []
    end

    test "a name with no contract is dropped rather than sent as a hole", %{live: live} do
      # Publishing already refuses this definition; a run is allowed to be more
      # forgiving than a publish.
      assert request_for(%{live | tools: ["code_scan", "invented"]})["tools"]
             |> Enum.map(& &1["name"]) == ["code_scan"]
    end

    test "a captured fixture's own tools win, so a replay is faithful", %{live: live} do
      # Replaying a trace should offer what was offered *then*, not what the
      # agent names now.
      captured = %{
        "messages" => [],
        "tools" => [%{"name" => "as_it_was", "parameters_schema" => %{}}]
      }

      assert [%{"name" => "as_it_was"}] =
               request_for(%{live | tools: ["code_scan"]}, captured)["tools"]
    end
  end

  describe "modes, and what each one is allowed to do" do
    setup do
      agent = Atelier.agent(Seed.conversation_key())
      live = Atelier.published_definition(agent.key)
      %{agent: agent, live: live}
    end

    @executor Atelier.actor("exec", permissions: [:view, :draft, :execute])
    @drafter Atelier.actor("kim", permissions: [:view, :draft])

    test "replay is the default, so nothing changes for a run that asks for nothing",
         %{agent: agent, live: live} do
      {:ok, run} = Atelier.run(agent.id, live, %{"messages" => []})

      assert run.status == "completed"
      assert run.execution["mode"] == "replay"
    end

    test "integration needs the execute permission", %{agent: agent, live: live} do
      # Drafting means you may spend money on a model. Executing means a file
      # gets written. Different questions, different answers.
      {:ok, run} =
        Atelier.run(agent.id, live, %{"messages" => []}, mode: :integration, actor: @drafter)

      assert run.status == "error"
      assert run.error =~ "execute permission"
    end

    test "a tool with effects and no sandbox cannot be executed, permission or not",
         %{agent: agent, live: live} do
      definition = %{live | tools: ["run_opentofu"]}

      {:ok, run} =
        Atelier.run(agent.id, definition, %{"messages" => []},
          mode: :integration,
          actor: @executor
        )

      assert run.status == "error"
      assert run.error =~ "run_opentofu"
      assert run.error =~ "cannot be executed"
    end

    test "the refusal is checked before anything runs, not at the screen",
         %{live: live} do
      # A screen is one way in. The gate lives where the run does.
      assert Atelier.run_refusal(%{live | tools: ["run_opentofu"]}, :integration,
               actor: @executor
             ) =~
               "run_opentofu"

      assert Atelier.run_refusal(live, :integration, actor: @drafter) =~ "execute permission"
      assert Atelier.run_refusal(live, :integration, actor: @executor) == nil
      # Nothing to refuse when nothing will be executed.
      assert Atelier.run_refusal(%{live | tools: ["run_opentofu"]}, :stubbed, actor: @drafter) ==
               nil
    end

    test "a mode this node cannot serve is refused rather than attempted",
         %{agent: agent, live: live} do
      # Restored on exit by the helper itself, back to the stub the setup block
      # installed.
      Atelier.Test.install_replay_only_runtime()

      {:ok, run} = Atelier.run(agent.id, live, %{"messages" => []}, mode: :stubbed)

      assert run.status == "error"
      assert run.error =~ "cannot run in stubbed mode"
    end
  end
end

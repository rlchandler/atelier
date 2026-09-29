defmodule Atelier.PublishTest do
  @moduledoc """
  The gate between an edited draft and production.

  Replacing a git pipeline with a database removed the one mandatory human check
  on production prompt behaviour. Everything here is that check, put back.
  """

  use Atelier.Test.DataCase, async: false

  @author Atelier.actor("ryan",
            name: "Ryan",
            permissions: [:view, :draft, :approve, :publish]
          )
  @reviewer Atelier.actor("sam",
              name: "Sam",
              permissions: [:view, :draft, :approve, :publish]
            )
  @viewer Atelier.actor("kim", permissions: [:view])

  # What a host's call sites say they supply — here, what the first host's
  # conversation site supplied. Installed only for the tests about it.
  defmodule CallSites do
    @behaviour Atelier.Context.Registry

    @impl true
    def available("conversation"), do: ["agent_id", "kind"]
    def available(_key), do: :unknown
  end

  setup do
    Atelier.Test.Seed.seed()
    Atelier.Test.install_stub_runtime()

    agent = Atelier.agent(Atelier.Test.Seed.conversation_key())
    live = Atelier.published_definition(agent.key)
    {:ok, draft} = Atelier.open_draft(agent, @author)

    {:ok, _draft} =
      Atelier.save_draft(draft, %{live | system_prompt: "You are terse."}, @author)

    agent = Atelier.agent(agent.key)
    {:ok, cr} = Atelier.propose(agent, @author, %{title: "Make it terse"})

    %{agent: agent, live: live, cr: cr}
  end

  describe "opening" do
    test "records the candidate, the base, and an opened event", %{agent: agent, cr: cr} do
      assert cr.status == "open"
      assert cr.candidate_version_id == agent.draft_version_id
      assert cr.base_version_id == agent.active_version_id
      assert [%{type: "opened", actor_id: "ryan"}] = Atelier.change_request_events(cr)
    end

    test "needs a draft to propose", %{agent: agent, cr: cr} do
      # The draft is proposed, so it cannot be discarded out from under the
      # request; withdrawing is the step that makes it discardable.
      {:ok, _} = Atelier.withdraw(cr, @author)
      {:ok, agent} = Atelier.discard_draft(agent, @author)

      assert {:error, :no_draft} = Atelier.propose(agent, @author, %{title: "nothing"})
    end

    test "needs the draft permission", %{agent: agent} do
      assert {:error, :forbidden} = Atelier.propose(agent, @viewer, %{title: "nope"})
    end
  end

  describe "approval" do
    test "the author cannot approve their own change", %{cr: cr} do
      assert {:error, :author_cannot_approve} = Atelier.approve(cr, @author)
      refute Atelier.approved?(cr)
    end

    test "someone else can", %{cr: cr} do
      assert {:ok, approved} = Atelier.approve(cr, @reviewer, "reads better")

      assert approved.status == "approved"
      assert Atelier.approved?(approved)
    end

    test "an anonymous request cannot — an approval by whoever held the token is not one", %{
      cr: cr
    } do
      anonymous = %{Atelier.anonymous_actor() | permissions: [:view, :approve]}

      assert {:error, :not_a_person} = Atelier.approve(cr, anonymous)
    end

    test "the approve permission is required", %{cr: cr} do
      assert {:error, :forbidden} = Atelier.approve(cr, @viewer)
    end

    test "editing the candidate afterwards invalidates the approval", %{
      agent: agent,
      cr: cr,
      live: live
    } do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      assert Atelier.approved?(cr)

      # The approval named a definition hash. Change the definition and it is an
      # approval of something else.
      draft = Atelier.draft(Atelier.agent(agent.key))

      {:ok, _} =
        Atelier.save_draft(
          draft,
          %{live | system_prompt: "Something different again."},
          @author
        )

      refute Atelier.approved?(cr)
      assert [_stale] = Atelier.stale_approvals(cr)
    end
  end

  describe "blockers" do
    test "an unapproved request cannot publish", %{cr: cr} do
      assert :not_approved in Atelier.blockers(cr, @author)
    end

    test "publishing needs the publish permission", %{cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      assert :no_publish_permission in Atelier.blockers(cr, @viewer)
    end

    test "a request whose base has moved is stale", %{agent: agent, cr: cr, live: live} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      # Something else published in the meantime.
      other =
        Atelier.Test.version(agent, %{live | system_prompt: "Landed first."}, status: "published")

      Atelier.Test.make_live(agent, other)

      assert Atelier.stale?(cr)
      assert :stale in Atelier.blockers(cr, @author)
    end

    test "reports every reason at once, not the first", %{cr: cr} do
      blockers = Atelier.blockers(cr, @viewer)

      assert :no_publish_permission in blockers
      assert :not_approved in blockers
    end
  end

  describe "required tests" do
    setup %{agent: agent} do
      {:ok, fixture} =
        Atelier.create_fixture(
          %{
            agent_id: agent.id,
            name: "asks something",
            input: %{"messages" => [%{"role" => "user", "content" => "hi"}]}
          },
          Atelier.Test.author()
        )

      %{fixture: fixture}
    end

    test "an agent with no required cases is not blocked by their absence", %{cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      refute :required_tests_failing in Atelier.blockers(cr, @author)
    end

    test "a failing required case blocks the publish", %{agent: agent, cr: cr, fixture: fixture} do
      {:ok, _} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "must mention deploys",
            fixture_id: fixture.id,
            required: true,
            assertions: [
              %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "deploys"}}
            ]
          },
          Atelier.Test.author()
        )

      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, candidate} = Atelier.candidate_definition(cr)
      {:ok, test_run} = Atelier.run_suite(agent.id, candidate)
      {:ok, cr} = Atelier.attach_test_run(cr, test_run.id)

      assert :required_tests_failing in Atelier.blockers(cr, @author)
      assert {:error, {:blocked, blockers}} = Atelier.publish(cr, @author)
      assert :required_tests_failing in blockers
    end

    test "a green suite for a different definition is not evidence about this one", %{
      agent: agent,
      cr: cr,
      fixture: fixture,
      live: live
    } do
      {:ok, _} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "always passes",
            fixture_id: fixture.id,
            required: true,
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      # A clean run — but of the live definition, not the candidate.
      {:ok, test_run} = Atelier.run_suite(agent.id, live)
      {:ok, cr} = Atelier.attach_test_run(cr, test_run.id)
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      assert :required_tests_failing in Atelier.blockers(cr, @author)
    end

    test "and a green suite for the candidate is", %{agent: agent, cr: cr, fixture: fixture} do
      {:ok, _} =
        Atelier.create_test_case(
          %{
            agent_id: agent.id,
            name: "always passes",
            fixture_id: fixture.id,
            required: true,
            assertions: [%{"tier" => "structural", "kind" => "no_error", "config" => %{}}]
          },
          Atelier.Test.author()
        )

      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, candidate} = Atelier.candidate_definition(cr)
      {:ok, test_run} = Atelier.run_suite(agent.id, candidate)
      {:ok, cr} = Atelier.attach_test_run(cr, test_run.id)

      assert Atelier.blockers(cr, @author) == []
    end
  end

  describe "editing an approved request's draft" do
    setup %{agent: agent, live: live, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      %{cr: cr, agent: agent, live: live}
    end

    test "the approval stops counting, and the stored status stops being true", %{
      agent: agent,
      live: live,
      cr: cr
    } do
      assert Atelier.approved?(cr)
      assert Atelier.change_request_status(cr) == "approved"

      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, _} = Atelier.save_draft(draft, %{live | system_prompt: "Terser still."}, @author)

      cr = Atelier.change_request(cr.id)

      # The row still says approved; nothing writes it back, because the edit
      # happens in the draft editor and knows nothing about requests.
      assert cr.status == "approved"
      refute Atelier.approved?(cr)

      # What a screen shows instead, so a chip cannot say "approved" about
      # something that cannot publish.
      assert Atelier.change_request_status(cr) == "open"
      assert :not_approved in Atelier.blockers(cr, @author)
      assert {:error, {:blocked, _}} = Atelier.publish(cr, @author)
    end

    test "approving again is what makes the approval about what would ship", %{
      agent: agent,
      live: live,
      cr: cr
    } do
      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, _} = Atelier.save_draft(draft, %{live | system_prompt: "Terser still."}, @author)

      cr = Atelier.change_request(cr.id)
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      assert Atelier.approved?(cr)
      assert Atelier.change_request_status(cr) == "approved"
      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "the draft cannot be discarded out from under the request", %{agent: agent, cr: cr} do
      # Discarding deletes the version row the request proposes, which would
      # leave a request that can never publish and cannot say why.
      assert {:error, {:proposed, id}} = Atelier.discard_draft(agent, @author)
      assert id == cr.id

      {:ok, _} = Atelier.withdraw(cr, @author)
      assert {:ok, _agent} = Atelier.discard_draft(agent, @author)
    end

    test "a settled request does not hold the draft", %{agent: agent, cr: cr} do
      {:ok, _} = Atelier.publish(cr, @author)

      # Publishing clears the draft; a fresh one is discardable, because the
      # request that proposed the old one is no longer in play.
      {:ok, _draft} = Atelier.open_draft(agent, @author)
      assert {:ok, _agent} = Atelier.discard_draft(Atelier.agent(agent.key), @author)
    end
  end

  describe "publishing" do
    test "makes the candidate live and clears the draft", %{agent: agent, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, published} = Atelier.publish(cr, @author)

      assert published.status == "published"
      assert published.published_by == "ryan"

      reloaded = Atelier.agent(agent.key)
      assert reloaded.active_version_id == cr.candidate_version_id
      assert reloaded.draft_version_id == nil

      definition = Atelier.published_definition(agent.key)
      version = Atelier.published_version(agent.key)
      assert definition.system_prompt == "You are terse."
      assert version.status == "published"
      assert version.approved_by == "sam"
    end

    test "takes effect for the runtime without a restart", %{agent: agent, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      # Warm the cache on the old definition first.
      assert Atelier.definition(agent.key).system_prompt =~ "DevOps AI assistant"

      {:ok, _} = Atelier.publish(cr, @author)

      assert Atelier.definition(agent.key).system_prompt == "You are terse."
    end

    test "records an activation rather than only flipping a pointer", %{agent: agent, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author)

      assert [activation] = Atelier.activations(agent.id)
      assert activation.version_id == cr.candidate_version_id
      assert activation.activated_by == "ryan"
      assert activation.percentage == 100
    end

    test "can publish to nobody, which is how the mechanism gets watched", %{agent: agent, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author, percentage: 0)

      [activation] = Atelier.activations(agent.id)
      assert activation.percentage == 0
      assert Atelier.activated_version(agent.id, %{"conversation_id" => "any"}) == nil
    end

    @tag :unwired
    test "publishing to nobody routes nobody", %{agent: agent, cr: cr} do
      # The test above proves the activation table records a 0% publish and
      # that `activated_version/2` reads it. Neither is the serving path:
      # `Resolver` reads `agents.active_version_id` and never consults
      # `Activations`, so the version a 0% publish froze is what every caller
      # gets. The mechanism the other test watches is not wired to anything.
      before = Atelier.definition(agent.key)

      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author, percentage: 0)
      Atelier.invalidate_all()

      assert Atelier.definition(agent.key) == before
    end
  end

  describe "taking effect everywhere" do
    test "a broadcast invalidation clears another node's cache", %{agent: agent, cr: cr} do
      # `invalidate/1` erases locally and broadcasts. A broadcast with no
      # subscriber goes nowhere, and a publish would then take effect only on the
      # node that performed it — every other node serving the previous definition
      # until it happened to restart. `CacheInvalidator` is that subscriber.
      {:ok, cr} = Atelier.approve(cr, @reviewer)

      assert Atelier.definition(agent.key).system_prompt =~ "DevOps AI assistant"
      {:ok, _} = Atelier.publish(cr, @author)

      # Simulate the far node: warm cache, then deliver the broadcast it would
      # have received.
      Atelier.definition(agent.key, fallback: fn -> raise "no fallback" end)
      Atelier.Test.deliver_invalidation(agent.key)

      assert Atelier.definition(agent.key).system_prompt == "You are terse."
    end

    test "the invalidator survives a message it does not understand", %{agent: agent} do
      send(Atelier.Test.invalidator(), :something_else)

      assert :sys.get_state(Atelier.Test.invalidator()) == %{}
      assert Process.alive?(Process.whereis(Atelier.Test.invalidator()))
      _ = agent
    end
  end

  describe "break-glass" do
    test "publishes without approval, and says so permanently", %{cr: cr} do
      assert {:ok, published} =
               Atelier.break_glass(cr, @author, "prod is down, prompt loops")

      assert published.status == "published"
      assert published.break_glass
      assert published.break_glass_reason =~ "prod is down"

      assert Enum.any?(Atelier.change_request_events(published), &(&1.type == "break_glass"))
    end

    test "requires a written reason", %{cr: cr} do
      assert {:error, :reason_required} = Atelier.break_glass(cr, @author, "   ")
    end

    test "still needs the publish permission", %{cr: cr} do
      assert {:error, :forbidden} = Atelier.break_glass(cr, @viewer, "urgent")
    end
  end

  describe "rollback" do
    test "needs no approval — requiring quorum to undo makes an outage longer", %{
      agent: agent,
      cr: cr
    } do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author)

      original = Atelier.version(agent.key, 1)
      agent = Atelier.agent(agent.key)

      assert {:ok, _agent} = Atelier.rollback(agent, original, @author, reason: "worse")

      definition = Atelier.published_definition(agent.key)
      assert definition.system_prompt =~ "DevOps AI assistant"
    end

    test "is recorded as a new activation, not a deletion", %{agent: agent, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author)

      original = Atelier.version(agent.key, 1)
      agent = Atelier.agent(agent.key)
      {:ok, _} = Atelier.rollback(agent, original, @author, reason: "worse")

      history = Atelier.activation_history(agent.id)

      assert length(history) == 2
      assert hd(history).reason == "worse"
      assert Enum.any?(history, & &1.deactivated_at)
    end

    test "refuses a version that was never published", %{agent: agent, live: live} do
      never =
        Atelier.Test.version(agent, %{live | system_prompt: "draft only"}, status: "draft")

      assert {:error, {:not_published, "draft"}} = Atelier.rollback(agent, never, @author)
    end

    test "a publish that fails part way through leaves no version marked published",
         %{agent: agent, cr: cr} do
      # A publish is five writes: the candidate becomes published, an activation
      # is recorded, the agent points at it, the act is audited, the request is
      # closed. They used to be five statements, so a failure after the first
      # left a version marked `published` that nothing routed to and no
      # activation stood behind — a state no screen expects and no rollback
      # undoes.
      #
      # An out-of-range percentage fails the activation, which is the second
      # write, with the first already applied.
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      candidate_id = cr.candidate_version_id
      live_before = Atelier.agent(agent.key).active_version_id

      assert_raise MatchError, fn -> Atelier.publish(cr, @author, percentage: 150) end

      assert Atelier.TestRepo.get(Atelier.Schema.Version, candidate_id).status == "draft"
      assert Atelier.agent(agent.key).active_version_id == live_before
      assert Atelier.change_request(cr.id).status == "approved"
    end
  end

  describe "blast radius" do
    test "names the compositions a change would reach", %{agent: agent, live: live} do
      step_key = "infra_build:generate-infrastructure-list"
      step_agent = Atelier.agent(step_key)
      step_definition = Atelier.published_definition(step_key)

      {:ok, draft} = Atelier.open_draft(step_agent, @author)

      {:ok, _} =
        Atelier.save_draft(draft, %{step_definition | system_prompt: "Changed."}, @author)

      step_agent = Atelier.agent(step_key)
      {:ok, cr} = Atelier.propose(step_agent, @author, %{title: "Tweak step one"})

      assert %{compositions: ["infra_build"]} = Atelier.blast_radius(cr)

      # The conversation agent is in no composition, so its radius is empty of them.
      _ = {agent, live}
    end
  end

  describe "the review surface" do
    test "is a structural diff of base against candidate", %{cr: cr} do
      diff = Atelier.review_diff(cr)

      assert "system_prompt" in diff["changed"]
      assert diff["system_prompt"]["to"] == "You are terse."
      refute diff["identical"]
    end
  end

  describe "a context variable nothing can supply" do
    # The gap this closes: a prompt could declare `{{tenant}}`, render correctly
    # in an experiment against a fixture that supplied it, publish cleanly, and
    # then blank on every production request — because the call site has no
    # tenant and never did. Knowable at publish, expensive afterwards.
    setup %{agent: agent} do
      previous = Application.get_env(:atelier, :context_registry)
      Application.put_env(:atelier, :context_registry, __MODULE__.CallSites)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:atelier, :context_registry, previous),
          else: Application.delete_env(:atelier, :context_registry)
      end)

      live = Atelier.published_definition(agent.key)
      %{live: live}
    end

    defp propose_with_variables(agent, live, variables) do
      {:ok, draft} = Atelier.open_draft(agent, @author, take_over: true)

      {:ok, _} =
        Atelier.save_draft(
          draft,
          %{
            live
            | system_prompt: "Advising {{tenant}}.",
              context_variables: Atelier.context_variable_list(variables)
          },
          @author
        )

      agent = Atelier.agent(agent.key)
      {:ok, cr} = Atelier.propose(agent, @author, %{title: "Add a variable"})
      {:ok, _} = Atelier.approve(cr, @reviewer)

      Atelier.change_request(cr.id)
    end

    test "blocks the publish and names it", %{agent: agent, live: live} do
      cr = propose_with_variables(agent, live, [%{name: "tenant", required: true}])

      assert {:unsatisfiable_context, ["tenant"]} in Atelier.blockers(cr, @author)

      assert {:error, {:blocked, blockers}} = Atelier.publish(cr, @author)
      assert {:unsatisfiable_context, ["tenant"]} in blockers
    end

    test "the live version is untouched by the refusal", %{agent: agent, live: live} do
      before = Atelier.agent(agent.key).active_version_id
      cr = propose_with_variables(agent, live, [%{name: "tenant", required: true}])

      {:error, {:blocked, _}} = Atelier.publish(cr, @author)

      assert Atelier.agent(agent.key).active_version_id == before
    end

    test "a default makes it publishable, because a default is a value", %{
      agent: agent,
      live: live
    } do
      cr =
        propose_with_variables(agent, live, [
          %{name: "tenant", required: true, default: "unspecified"}
        ])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:unsatisfiable_context, _}, &1)
             )

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "a name the call site does supply is publishable", %{agent: agent, live: live} do
      cr = propose_with_variables(agent, live, [%{name: "agent_id", required: true}])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:unsatisfiable_context, _}, &1)
             )

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "break-glass is still a way past it, and still on the record", %{
      agent: agent,
      live: live
    } do
      # Break-glass exists for an incident, and an incident is exactly when a
      # correct gate is the wrong thing to be stuck behind. It stays recorded.
      cr = propose_with_variables(agent, live, [%{name: "tenant", required: true}])

      assert {:ok, published} = Atelier.break_glass(cr, @author, "prod is down")
      assert published.break_glass
    end
  end

  describe "a tool nothing implements" do
    # The draft editor has said "Cannot be published" about this since it was
    # written. Only the editor believed it: the check lived in the UI and in
    # transfer validation, and never in the list `Atelier.publish/3` consults.
    setup %{agent: agent} do
      live = Atelier.published_definition(agent.key)

      {:ok, _} =
        Atelier.upsert_tool(
          %{name: "not_written_yet", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      %{live: live}
    end

    defp propose_with_tools(agent, live, tools) do
      {:ok, draft} = Atelier.open_draft(agent, @author, take_over: true)
      {:ok, _} = Atelier.save_draft(draft, %{live | tools: tools}, @author)

      agent = Atelier.agent(agent.key)
      {:ok, cr} = Atelier.propose(agent, @author, %{title: "Add a tool"})
      {:ok, _} = Atelier.approve(cr, @reviewer)

      Atelier.change_request(cr.id)
    end

    test "blocks the publish and names it", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, ["not_written_yet"])

      assert {:unimplemented_tools, ["not_written_yet"]} in Atelier.blockers(cr, @author)
      assert {:error, {:blocked, blockers}} = Atelier.publish(cr, @author)
      assert {:unimplemented_tools, ["not_written_yet"]} in blockers
    end

    test "an implemented tool publishes", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, ["code_scan"])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:unimplemented_tools, _}, &1)
             )

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "naming no tools at all is not a problem", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, [])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:unimplemented_tools, _}, &1)
             )

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "break-glass still gets past it", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, ["not_written_yet"])

      assert {:ok, published} = Atelier.break_glass(cr, @author, "prod is down")
      assert published.break_glass
    end
  end

  describe "a tool whose code does not match its contract" do
    # Distinct from the tool nobody wrote, and worse: the catalog looks fine, the
    # agent looks fine, and the model is told one thing while the code does
    # another. Only a comparison catches it.
    setup %{agent: agent} do
      live = Atelier.published_definition(agent.key)

      # `code_scan` is implemented and reads `path`. Say it takes something else.
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            inputs: [%{"name" => "repository", "type" => "string", "required" => true}],
            output: %{"type" => "string", "description" => "JSON summary."}
          },
          Atelier.Test.author()
        )

      %{live: live}
    end

    test "blocks the publish, and says which way it disagrees", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, ["code_scan"])

      assert {:unfulfilled_tools, ["code_scan"]} in Atelier.blockers(cr, @author)
      assert {:error, {:blocked, blockers}} = Atelier.publish(cr, @author)
      assert {:unfulfilled_tools, ["code_scan"]} in blockers
    end

    test "is not reported as unimplemented — it is implemented", %{agent: agent, live: live} do
      cr = propose_with_tools(agent, live, ["code_scan"])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:unimplemented_tools, _}, &1)
             )
    end

    test "fixing the contract unblocks it", %{agent: agent, live: live} do
      # The fix is a contract change, not a deploy: say what the code takes.
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            inputs: [%{"name" => "path", "type" => "string", "required" => true}],
            output: %{"type" => "string", "description" => "JSON summary."}
          },
          Atelier.Test.author()
        )

      cr = propose_with_tools(agent, live, ["code_scan"])

      refute Enum.any?(Atelier.blockers(cr, @author), &match?({:unfulfilled_tools, _}, &1))
      assert {:ok, _} = Atelier.publish(cr, @author)
    end
  end

  describe "middleware at the gate" do
    setup %{agent: agent} do
      Atelier.seed_middleware_contracts()
      live = Atelier.published_definition(agent.key)
      %{live: live}
    end

    defp propose_with_middleware(agent, live, middleware) do
      {:ok, draft} = Atelier.open_draft(agent, @author, take_over: true)
      {:ok, _} = Atelier.save_draft(draft, %{live | middleware: middleware}, @author)

      agent = Atelier.agent(agent.key)
      {:ok, cr} = Atelier.propose(agent, @author, %{title: "Change the stack"})
      {:ok, _} = Atelier.approve(cr, @reviewer)

      Atelier.change_request(cr.id)
    end

    test "a definition without observability publishes, because the runtime adds it" do
      # The trace is not the definition's to carry: `Atelier.Runtime.Sagents`
      # adds the capture middleware to every agent it builds. Nothing a
      # definition omits can take the trace away, so nothing about it is
      # refused at the gate.
      agent = Atelier.agent(Atelier.Test.Seed.conversation_key())
      live = Atelier.published_definition(agent.key)

      cr = propose_with_middleware(agent, live, [%{"name" => "Summarization"}])

      refute Enum.any?(
               Atelier.blockers(cr, @author),
               &match?({:missing_locked_middleware, _}, &1)
             )

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "middleware nothing implements blocks separately", %{agent: agent, live: live} do
      {:ok, _} = Atelier.upsert_middleware(%{name: "NeverWritten"})

      cr =
        propose_with_middleware(agent, live, [
          %{"name" => "Observability"},
          %{"name" => "NeverWritten"}
        ])

      blockers = Atelier.blockers(cr, @author)

      # Two different problems with two different fixes: one needs code written,
      # the other needs an entry put back.
      assert {:unimplemented_middleware, ["NeverWritten"]} in blockers
      refute Enum.any?(blockers, &match?({:missing_locked_middleware, _}, &1))
    end

    test "a complete stack publishes", %{agent: agent, live: live} do
      cr =
        propose_with_middleware(agent, live, [
          %{"name" => "Observability"},
          %{"name" => "Summarization"}
        ])

      assert {:ok, _} = Atelier.publish(cr, @author)
    end

    test "a new draft carries what the live version carries, and nothing added", %{
      agent: agent,
      live: live,
      cr: cr
    } do
      # Nothing is injected into a draft any more: the capture middleware is
      # the runtime's, so there is nothing an author must be given up front and
      # nothing they can be refused for later.
      {:ok, _} = Atelier.withdraw(cr, @author)
      {:ok, _} = Atelier.discard_draft(agent, @author)
      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, definition} = Atelier.definition_from_map(draft.definition)

      assert Atelier.middleware_names(definition.middleware) ==
               Atelier.middleware_names(live.middleware)
    end
  end
end

defmodule Atelier.ChainsRunnerTest do
  @moduledoc """
  A chain runs through one runner, step by step, with the hand-off, the gate,
  the verification, and the repair rule the chain declares — and a host adds
  context and checks through `Atelier.Chains.Host`, played here by a stub.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Seed
  alias Atelier.Subject

  # A host that does what the test process tells it to. The runner is
  # synchronous, so the process dictionary is test-isolated.
  defmodule StubHost do
    @behaviour Atelier.Chains.Host

    @impl true
    def step_context(_run, step),
      do: Process.get(:chain_context, %{}) |> Map.get(step["name"], %{})

    @impl true
    def build_opts(_run, _step), do: Process.get(:chain_build_opts, [])

    @impl true
    def verify(_run, step, name) do
      case Process.get(:chain_verify) do
        fun when is_function(fun, 2) -> fun.(step, name)
        _ -> :ok
      end
    end

    @impl true
    def on_step(event, _run, step, payload) do
      send(self(), {:chain_step, event, step["name"], payload})
      :ok
    end
  end

  @actor Atelier.actor("ryan", permissions: [:view, :draft, :execute])

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    previous = Application.get_env(:atelier, :chain_host)
    Application.put_env(:atelier, :chain_host, StubHost)
    on_exit(fn -> Application.put_env(:atelier, :chain_host, previous) end)

    chain = Atelier.chain(Seed.chain_key())
    version = Atelier.chain_version(chain.key)

    {:ok, fixture} =
      Atelier.create_fixture(Subject.chain(chain), %{
        name: "a small app",
        input: %{
          "messages" => [%{"role" => "user", "content" => "# Project context\nA Phoenix app."}],
          # What the step prompts declare; production's chain host supplies
          # these, and a fixture is a frozen stand-in for it.
          "context" => %{"workdir" => "/tmp/infra-build/test", "plan_json" => "{}"}
        }
      })

    %{chain: chain, version: version, fixture: fixture}
  end

  # A version of the chain with the testing keys on its steps.
  defp version_with(chain, version, overrides) do
    steps =
      Enum.map(version.steps, fn step ->
        Map.merge(step, Map.get(overrides, step["name"], %{}))
      end)

    {:ok, custom} = Atelier.create_chain_version(chain, steps, status: "published")
    custom
  end

  describe "tracing a step" do
    test "the runtime is told which chain run and step it is running" do
      test = self()

      Atelier.Test.install_stub_runtime(
        content: fn _definition, _input, opts ->
          send(test, {:step_opts, opts})
          "done"
        end
      )

      chain = Atelier.chain(Seed.chain_key())

      {:ok, run} =
        Atelier.run_chain(chain, %{"messages" => [%{"role" => "user", "content" => "go"}]},
          approve: true
        )

      assert_receive {:step_opts, opts}
      assert opts[:chain_run_id] == run.id
      assert opts[:step_position] == 1
      assert opts[:step_name] == "Generate Infrastructure List"

      # The step run the trace would name is the one recorded on the chain run.
      [first | _] = Atelier.chain_step_runs(run)
      assert opts[:step_run_id] == first.id
    end
  end

  describe "running end to end" do
    test "produces one chain run with one step run per step", %{chain: chain, fixture: fixture} do
      {:ok, run} = Atelier.run_chain(chain, fixture, mode: :replay, approve: true)

      assert run.subject == "chain"
      assert run.status == "completed"
      assert run.mode == "replay"
      assert run.target_kind == "chain_version"
      assert run.fixture_id == fixture.id

      steps = Atelier.chain_step_runs(run)
      assert length(steps) == 5
      assert Enum.map(steps, & &1.step_position) == [1, 2, 3, 4, 5]
      assert Enum.all?(steps, &(&1.parent_run_id == run.id and &1.subject == "chain"))

      assert Enum.map(run.execution["steps"], & &1["name"]) ==
               Enum.map(steps, &String.replace(&1.label, ~r/^step \d+ · /, ""))

      # The last step's answer is the chain's, and every step's turns are on it.
      assert Atelier.response_text(run) == "stub response"
      assert length(run.execution["interactions"]) == 5

      # Step runs stay off the subject's list; they are read through their chain run.
      assert [%{id: id}] = Atelier.runs(Subject.chain(chain))
      assert id == run.id
    end

    test "accumulates the input and prior outputs into each step's turn", %{
      chain: chain,
      fixture: fixture
    } do
      {:ok, run} = Atelier.run_chain(chain, fixture)
      [first, second | _] = Atelier.chain_step_runs(run)

      first_turn = first.request["messages"] |> List.first() |> Map.get("content")
      assert first_turn =~ "A Phoenix app."
      assert first_turn =~ "# Your task"
      refute first_turn =~ "# Prior step outputs"

      second_turn = second.request["messages"] |> List.first() |> Map.get("content")
      assert second_turn =~ "A Phoenix app."
      assert second_turn =~ "# Prior step outputs"
      assert second_turn =~ "## Generate Infrastructure List"
      assert second_turn =~ "stub response"
    end

    test "last_message hands over the previous answer alone", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      custom =
        version_with(chain, version, %{"Terraform Generator" => %{"handoff" => "last_message"}})

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)
      [_first, second | _] = Atelier.chain_step_runs(run)

      assert [%{"role" => "user", "content" => "stub response"}] = second.request["messages"]
    end

    test "the host's context fills a step's declared variables", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      agent = Atelier.agent("infra_build:terraform-generator")
      live = Atelier.published_definition(agent.key)

      {:ok, draft} = Atelier.open_draft(agent, @actor)

      {:ok, _} =
        Atelier.save_draft(
          draft,
          %{
            live
            | system_prompt: live.system_prompt <> "\n\nWrite into {{workdir}}.",
              context_variables:
                Atelier.context_variable_list([%{"name" => "workdir", "required" => true}])
          },
          @actor
        )

      # Pin the step to the draft, so the chain runs the prompt that names workdir.
      draft = Atelier.draft(Atelier.agent(agent.key))

      custom =
        version_with(chain, version, %{
          "Terraform Generator" => %{"agent_version" => draft.version, "context" => ["workdir"]}
        })

      Process.put(:chain_context, %{"Terraform Generator" => %{"workdir" => "/tmp/infra-build/x"}})

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)
      assert run.status == "completed"

      [_, generator | _] = Atelier.chain_step_runs(run)
      assert generator.request["system"] =~ "Write into /tmp/infra-build/x."
    end
  end

  describe "gates, verification, and repair" do
    test "a gate stops advance until approved, from either side", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      custom = version_with(chain, version, %{"Run Plan" => %{"gate" => "approval"}})

      {:ok, run} = Atelier.start_chain(custom, fixture)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:gated, run, %{"name" => "Run Plan"}} = Atelier.advance_chain(run)
      assert run.status == "gated"
      assert length(run.execution["steps"]) == 3

      # Still gated: asking again runs nothing.
      assert {:gated, _run, _} = Atelier.advance_chain(run)
      assert length(Atelier.chain_step_runs(run)) == 3

      {:ok, run} = Atelier.approve_chain(run, @actor)
      assert run.execution["approved_by"] == "ryan"
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:done, run} = Atelier.advance_chain(run)
      assert run.status == "completed"

      # `run/3` without approval parks; with it, it finishes.
      {:ok, parked} = Atelier.run_chain(custom, fixture)
      assert parked.status == "gated"
      {:ok, finished} = Atelier.run_chain(custom, fixture, approve: true)
      assert finished.status == "completed"
    end

    @tag :phase2
    test "two gates need two approvals", %{chain: chain, version: version, fixture: fixture} do
      # `gated?/2` asks `execution["approved"] != true` and `approve/2` sets
      # that once, for the run rather than for the gate — so approving the
      # first gate opens every later one. `approve/2`'s own doc and
      # docs/chains.md both say the opposite.
      custom =
        version_with(chain, version, %{
          "Terraform Generator" => %{"gate" => "approval"},
          "Run Plan" => %{"gate" => "approval"}
        })

      {:ok, run} = Atelier.start_chain(custom, fixture)
      assert {:advanced, run} = Atelier.advance_chain(run)

      assert {:gated, run, %{"name" => "Terraform Generator"}} = Atelier.advance_chain(run)
      {:ok, run} = Atelier.approve_chain(run, @actor)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:advanced, run} = Atelier.advance_chain(run)

      # The second gate must stop the run on its own account.
      assert {:gated, run, %{"name" => "Run Plan"}} = Atelier.advance_chain(run)
      assert run.status == "gated"

      {:ok, run} = Atelier.approve_chain(run, @actor)
      assert {:advanced, run} = Atelier.advance_chain(run)
      assert {:done, run} = Atelier.advance_chain(run)
      assert run.status == "completed"
    end

    @tag :phase2
    test "advancing the same run twice does not run a step twice", %{
      chain: chain,
      fixture: fixture
    } do
      # `advance/2` re-reads the run and writes unconditionally, so two drivers
      # holding the same run both execute the next step. Rare with a chain and
      # the normal case once a pattern fans out, so the engine has to claim a
      # node before running it.
      {:ok, run} = Atelier.start_chain(chain, fixture)

      stale = run
      assert {:advanced, _fresh} = Atelier.advance_chain(run)
      Atelier.advance_chain(stale)

      # One step asked for, one step run.
      assert length(Atelier.chain_step_runs(Atelier.run(run.id))) == 1
    end

    test "a verify failure re-runs the step with the failure appended, then passes", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      custom =
        version_with(chain, version, %{
          "Terraform Generator" => %{"verify" => "terraform_output", "repair" => %{"max" => 3}}
        })

      {:ok, counter} = Agent.start_link(fn -> 0 end)

      Process.put(:chain_verify, fn
        %{"name" => "Terraform Generator"}, "terraform_output" ->
          n = Agent.get_and_update(counter, &{&1 + 1, &1 + 1})
          if n == 1, do: {:error, "network.tf was never written"}, else: :ok

        _step, _name ->
          :ok
      end)

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)
      assert run.status == "completed"

      generator_runs = run |> Atelier.chain_step_runs() |> Enum.filter(&(&1.step_position == 2))
      assert length(generator_runs) == 2

      assert Enum.map(generator_runs, & &1.label) == [
               "step 2 · Terraform Generator",
               "step 2 · Terraform Generator · attempt 2"
             ]

      repair_turn =
        generator_runs
        |> List.last()
        |> Map.get(:request)
        |> get_in(["messages"])
        |> List.first()
        |> Map.get("content")

      assert repair_turn =~ "# Fix these errors (required)"
      assert repair_turn =~ "network.tf was never written"

      assert_received {:chain_step, :repairing, "Terraform Generator",
                       %{reason: "network.tf was never written"}}

      assert Enum.find(run.execution["steps"], &(&1["name"] == "Terraform Generator"))["attempts"] ==
               2
    end

    test "exhausting the repair cap fails the chain naming the step", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      custom =
        version_with(chain, version, %{
          "Terraform Generator" => %{"verify" => "terraform_output", "repair" => %{"max" => 2}}
        })

      Process.put(:chain_verify, fn
        %{"name" => "Terraform Generator"}, _name -> {:error, "still wrong"}
        _step, _name -> :ok
      end)

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)

      assert run.status == "error"
      assert run.error =~ "step 2 (Terraform Generator)"
      assert run.error =~ "still wrong"
      assert length(Enum.filter(Atelier.chain_step_runs(run), &(&1.step_position == 2))) == 3
      assert_received {:chain_step, :failed, "Terraform Generator", _}
    end

    test "a cross-step repair re-runs the named step, then this one", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      custom =
        version_with(chain, version, %{
          "Run Plan" => %{
            "verify" => "plan_output",
            "repair" => %{"max" => 1, "step" => "Terraform Generator"}
          }
        })

      {:ok, counter} = Agent.start_link(fn -> 0 end)

      Process.put(:chain_verify, fn
        %{"name" => "Run Plan"}, "plan_output" ->
          n = Agent.get_and_update(counter, &{&1 + 1, &1 + 1})
          if n == 1, do: {:error, "tofu plan failed"}, else: :ok

        _step, _name ->
          :ok
      end)

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)
      assert run.status == "completed"

      positions = run |> Atelier.chain_step_runs() |> Enum.map(& &1.step_position)
      # 1, 2, 3, 4 (plan, fails), 2 (repair), 4 (plan again), 5
      assert positions == [1, 2, 2, 3, 4, 4, 5]
    end

    test "a verify nobody implements fails the step rather than passing it", %{
      chain: chain,
      version: version,
      fixture: fixture
    } do
      Application.put_env(:atelier, :chain_host, nil)
      custom = version_with(chain, version, %{"Cost Estimator" => %{"verify" => "cost_json"}})

      {:ok, run} = Atelier.run_chain(custom, fixture, approve: true)
      assert run.status == "error"
      assert run.error =~ "no chain host implements verify"
    end

    test "a step that errors stops the chain and names itself", %{chain: chain, fixture: fixture} do
      Atelier.Test.install_stub_runtime(result: {:error, "provider down"})

      {:ok, run} = Atelier.run_chain(chain, fixture)
      assert run.status == "error"
      assert run.error =~ "step 1 (Generate Infrastructure List)"
      assert run.error =~ "provider down"

      # Phase 2 changes this to record the failed attempt. Until then this
      # asserts what the runner does, so the change shows up as a diff here
      # rather than passing unnoticed.
      assert run.execution["steps"] == []
    end

    @tag :phase2
    test "an errored attempt is recorded, not forgotten", %{chain: chain, fixture: fixture} do
      # `attempt/5` only calls `note_attempt` after `{:ok, step_run}`, so a step
      # run that errored is absent from `execution["attempts"]` and
      # `["interactions"]`. `attempts_so_far/2` then undercounts and the
      # "attempt N" label is wrong after a retry — and the step run itself is
      # in the database, orphaned from the record that should name it.
      Atelier.Test.install_stub_runtime(result: {:error, "provider down"})

      {:ok, run} = Atelier.run_chain(chain, fixture)

      assert run.status == "error"
      assert [attempt] = run.execution["attempts"]
      assert attempt["step"] == "Generate Infrastructure List"
      assert attempt["status"] == "error"

      # The orphan: a step run exists for the failure and the chain run does
      # not mention it.
      assert [step_run] = Atelier.chain_step_runs(run)
      assert step_run.status == "error"
      assert attempt["run_id"] == step_run.id
    end
  end

  describe "step data is validated" do
    test "a repair naming a step the chain does not have is refused", %{
      chain: chain,
      version: version
    } do
      steps = Enum.map(version.steps, &Map.put(&1, "repair", %{"max" => 1, "step" => "Nope"}))
      assert {:error, changeset} = Atelier.create_chain_version(chain, steps)
      assert Enum.any?(errors_on(changeset).steps, &(&1 =~ "does not have"))
    end

    test "an unknown hand-off or gate is refused", %{chain: chain, version: version} do
      [first | rest] = version.steps

      assert {:error, _} =
               Atelier.create_chain_version(chain, [Map.put(first, "handoff", "telepathy") | rest])

      assert {:error, _} =
               Atelier.create_chain_version(chain, [Map.put(first, "gate", "vibes") | rest])
    end
  end

  describe "chain cases and the suite" do
    test "a case asserts against the chain run, and step_completed reads its steps", %{
      chain: chain,
      fixture: fixture
    } do
      {:ok, test_case} =
        Atelier.create_test_case(Subject.chain(chain), %{
          name: "ends with the stub, having planned",
          fixture_id: fixture.id,
          test_class: "replay",
          assertions: [
            %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "stub"}},
            %{
              "tier" => "structural",
              "kind" => "step_completed",
              "config" => %{"name" => "Run Plan"}
            },
            %{"tier" => "structural", "kind" => "step_completed", "config" => %{"name" => "Nope"}}
          ]
        })

      version = Atelier.chain_version(chain.key)

      # This case alone: the chain also carries the one the import brought, and
      # what is under test here is how these assertions read a chain run.
      {:ok, test_run} =
        Atelier.run_suite(Subject.chain(chain), version, case_ids: [test_case.id])

      assert test_run.subject == "chain"
      assert test_run.total == 1 and test_run.failed == 1

      [result] = test_run.results

      outcomes =
        Map.new(result.assertion_results, &{&1["config"]["name"] || &1["kind"], &1["outcome"]})

      assert outcomes["contains"] == "pass"
      assert outcomes["Run Plan"] == "pass"
      assert outcomes["Nope"] == "fail"

      [run_id] = result.run_ids
      assert Atelier.run(run_id).subject == "chain"
    end
  end
end

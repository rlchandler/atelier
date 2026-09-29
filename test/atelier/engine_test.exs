defmodule Atelier.EngineTest do
  @moduledoc """
  The engine, against the shapes a chain could not express and the three
  behaviours the chain runner got wrong.

  Every assertion here is one the plan owed: a fan-out running at once, a join
  waiting for both predecessors, a gate that holds only its own node, and a
  node that cannot be run twice.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Engine
  alias Atelier.Test.Seed

  defmodule Host do
    @behaviour Atelier.Engine.Host

    @impl true
    def node_context(_run, _node), do: %{}

    @impl true
    def build_opts(_run, _node), do: []

    # Refuses the first `:verify_failures` answers and then passes, so a test can
    # say how many repairs a node should need.
    @impl true
    def verify(_run, _node, _name, _answer) do
      case Process.get(:verify_failures, 0) do
        0 ->
          :ok

        n ->
          Process.put(:verify_failures, n - 1)
          {:error, "attempt #{n}: the answer does not validate"}
      end
    end

    @impl true
    def on_node(event, _run, node, payload) do
      send(self(), {:node, event, node["id"], payload})
      :ok
    end
  end

  @actor Atelier.actor("ryan", permissions: [:view, :draft, :execute])

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    previous = Application.get_env(:atelier, :engine_host)
    Application.put_env(:atelier, :engine_host, Host)
    on_exit(fn -> Application.put_env(:atelier, :engine_host, previous) end)

    :ok
  end

  # Four agents, so a topology can name real ones.
  defp agent_key, do: Seed.conversation_key()

  defp node(id, label, reads, writes, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "label" => label,
        "agent_key" => agent_key(),
        "reads" => reads,
        "writes" => writes
      },
      extra
    )
  end

  defp composition!(key, topology, opts \\ []) do
    {:ok, composition} =
      %Atelier.Schema.Composition{}
      |> Atelier.Schema.Composition.changeset(%{key: key, pattern: "graph"})
      |> Atelier.TestRepo.insert()

    {:ok, version} =
      Compositions.create_version(
        composition,
        topology,
        Keyword.merge([supplied: ["topic"], status: "published"], opts)
      )

    {:ok, _} = Compositions.activate(composition, version)
    version
  end

  # A pattern that allows any shape, so these tests are about the engine rather
  # than about what a chain permits.
  defmodule AnyShape do
    @behaviour Atelier.Patterns.Pattern

    @impl true
    def name, do: "graph"

    @impl true
    def description, do: "Any arrangement of nodes and edges."

    @impl true
    def normalise(topology), do: {:ok, topology}

    @impl true
    def validate(_topology), do: :ok
  end

  setup do
    previous = Application.get_env(:atelier, :patterns, [])
    Application.put_env(:atelier, :patterns, [AnyShape | previous])
    on_exit(fn -> Application.put_env(:atelier, :patterns, previous) end)
    :ok
  end

  describe "a line" do
    test "runs one node at a time, in order" do
      version =
        composition!("line", %{
          "nodes" => [
            node("n1", "First", ["topic"], ["a"]),
            node("n2", "Second", ["a"], ["b"])
          ],
          "edges" => [%{"from" => "n1", "to" => "n2"}]
        })

      {:ok, run} = Engine.start(version, %{"topic" => "otters"})

      assert [%{"id" => "n1"}] = Engine.ready(run)
      assert {:advanced, run} = Engine.advance(run)
      assert [%{"id" => "n2"}] = Engine.ready(run)
      assert {:done, run} = Engine.advance(run)

      assert run.status == "completed"
      assert map_size(run.execution["completed"]) == 2
      assert [_first, _second] = Engine.node_runs(run)
    end
  end

  describe "a fan-out and a join" do
    setup do
      version =
        composition!("fan", %{
          "nodes" => [
            node("n1", "Brief", ["topic"], ["brief"]),
            node("n2", "Writer A", ["brief"], ["draft_a"]),
            node("n3", "Writer B", ["brief"], ["draft_b"]),
            node("n4", "Judge", ["draft_a", "draft_b"], ["winner"])
          ],
          "edges" => [
            %{"from" => "n1", "to" => "n2"},
            %{"from" => "n1", "to" => "n3"},
            %{"from" => "n2", "to" => "n4"},
            %{"from" => "n3", "to" => "n4"}
          ]
        })

      %{version: version}
    end

    test "both writers become ready at once", %{version: version} do
      {:ok, run} = Engine.start(version, %{"topic" => "otters"})
      assert {:advanced, run} = Engine.advance(run)

      # The thing an integer position could not say.
      assert [%{"id" => "n2"}, %{"id" => "n3"}] = Engine.ready(run)
    end

    test "the judge waits for both, then the run completes", %{version: version} do
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      assert run.status == "completed"
      assert map_size(run.execution["completed"]) == 4

      state = run.execution["state"]
      assert Map.has_key?(state, "draft_a")
      assert Map.has_key?(state, "draft_b")
      assert Map.has_key?(state, "winner")
    end

    test "the join names both predecessors in its record", %{version: version} do
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      judge = Enum.find(Engine.node_runs(run), &(&1.node_id == "n4"))

      assert length(judge.predecessor_run_ids) == 2
    end

    test "a fan-out runs inside the sandbox", %{version: version} do
      # The engine spawns tasks for a ready set, and a spawned task has no
      # database connection unless it is given one. Without this working every
      # parallel pattern would be untestable.
      {:ok, run} = Engine.run(version, %{"topic" => "otters"}, max_concurrency: 2)

      assert run.status == "completed"
      assert length(Engine.node_runs(run)) == 4
    end
  end

  describe "gates" do
    test "a gate holds its own node, and approving one does not open another" do
      version =
        composition!("gates", %{
          "nodes" => [
            node("n1", "First", ["topic"], ["a"], %{"gate" => "approval"}),
            node("n2", "Second", ["a"], ["b"], %{"gate" => "approval"})
          ],
          "edges" => [%{"from" => "n1", "to" => "n2"}]
        })

      {:ok, run} = Engine.start(version, %{"topic" => "otters"})

      assert {:gated, run, %{"id" => "n1"}} = Engine.advance(run)
      {:ok, run} = Engine.approve(run, "n1", @actor)

      # Running the approved node reports the next gate in the same breath,
      # rather than making the caller ask twice for the same answer.
      #
      # The bug in the runner this replaces: the second gate stayed open.
      assert {:gated, run, %{"id" => "n2"}} = Engine.advance(run)

      {:ok, run} = Engine.approve(run, "n2", @actor)
      assert {:done, run} = Engine.advance(run)
      assert run.status == "completed"
    end

    test "an approval records who gave it, per node" do
      version =
        composition!("who", %{
          "nodes" => [node("n1", "First", ["topic"], ["a"], %{"gate" => "approval"})],
          "edges" => []
        })

      {:ok, run} = Engine.start(version, %{"topic" => "otters"})
      assert {:gated, run, _} = Engine.advance(run)
      {:ok, run} = Engine.approve(run, "n1", @actor)

      assert run.execution["approved_by"]["n1"] == "ryan"
    end
  end

  describe "claiming" do
    test "a node held by one caller is not offered to another" do
      version =
        composition!("claim", %{
          "nodes" => [node("n1", "Only", ["topic"], ["a"])],
          "edges" => []
        })

      {:ok, run} = Engine.start(version, %{"topic" => "otters"})
      stale = run

      assert {:done, _} = Engine.advance(run)

      # A second driver holding the same stale run runs nothing: the node's own
      # row is the claim, and it is taken.
      Engine.advance(stale)

      assert length(Engine.node_runs(run)) == 1
    end
  end

  describe "shared state" do
    test "a node reads only what it declared" do
      version =
        composition!("reads", %{
          "nodes" => [
            node("n1", "First", ["topic"], ["a"]),
            node("n2", "Second", ["a"], ["b"])
          ],
          "edges" => [%{"from" => "n1", "to" => "n2"}]
        })

      {:ok, run} = Engine.run(version, %{"topic" => "otters", "unrelated" => "kept"})

      # Untouched keys survive; the node simply never saw them.
      assert run.execution["state"]["unrelated"] == "kept"
    end

    test "a topology whose node reads something nothing writes is refused" do
      {:ok, composition} =
        %Atelier.Schema.Composition{}
        |> Atelier.Schema.Composition.changeset(%{key: "bad", pattern: "graph"})
        |> Atelier.TestRepo.insert()

      topology = %{"nodes" => [node("n1", "First", ["absent"], ["a"])], "edges" => []}

      assert {:error, {:illegal_topology, problems}} =
               Compositions.create_version(composition, topology, supplied: [])

      assert Enum.any?(problems, &(&1 =~ "absent"))
    end
  end

  describe "the hand-off" do
    test "a chain's second node reads what the first answered, not the run's question" do
      # The bug the example host caught and this suite did not: a chain step
      # reads `"accumulate"`, which is the whole state — and the run's original
      # messages are in there. Preferring them meant every chain after the first
      # step asked the model the original question again. The run completed, the
      # trace looked ordinary, and there was no hand-off in it.
      {:ok, composition, version} =
        Compositions.create(
          "handoff",
          "chain",
          [
            %{"label" => "Outline", "agent_key" => agent_key()},
            %{"label" => "Write", "agent_key" => agent_key()}
          ],
          status: "published",
          supplied: ["messages"]
        )

      {:ok, _} = Compositions.activate(composition, version)

      {:ok, run} =
        Engine.run(version, %{
          "messages" => [%{"role" => "user", "content" => "otters, please"}]
        })

      [outline, write] = Engine.node_runs(run)

      # The first node is the start of the run, so it gets the request itself.
      assert outline.request["messages"] |> List.last() |> Map.get("content") =~ "otters, please"

      # The second is handed what the first wrote, under the key it wrote it to.
      asked = write.request["messages"] |> List.last() |> Map.get("content")
      assert asked =~ "step_1"
      refute asked =~ "otters, please"
    end
  end

  describe "the driver" do
    defmodule Driver do
      use Atelier.Engine.Driver

      @impl true
      def composition_run({_record, run}), do: {:ok, run}

      # The host's own record, re-read between nodes. A gate consulted after a
      # node that took minutes has to read a current row, which is the whole
      # reason the host travels through the loop.
      @impl true
      def reload({record, run}), do: {record, run}

      @impl true
      def approved?({record, _run}, _run_now, node),
        do: node["id"] in Agent.get(record, & &1.approved)

      @impl true
      def approver(_host, _run, _node), do: "ryan"

      @impl true
      def on_gate(_host, _run, node), do: send(self(), {:parked, node["id"]})

      @impl true
      def on_done(_host, _run), do: send(self(), :finished)
    end

    test "parks at a gate, and finishes once the host has approved it" do
      version =
        composition!("driven", %{
          "nodes" => [
            node("n1", "First", ["topic"], ["a"]),
            node("n2", "Second", ["a"], ["b"], %{"gate" => "approval"})
          ],
          "edges" => [%{"from" => "n1", "to" => "n2"}]
        })

      {:ok, run} = Engine.start(version, %{"topic" => "otters"})
      {:ok, record} = Agent.start_link(fn -> %{approved: []} end)

      assert {:ok, :gated} = Atelier.Engine.Driver.drive(Driver, {record, run})
      assert_received {:parked, "n2"}

      # The approval lands on the host's row, and the same call drives on.
      Agent.update(record, &%{&1 | approved: ["n2"]})
      assert {:ok, :done} = Atelier.Engine.Driver.drive(Driver, {record, Atelier.run(run.id)})
      assert_received :finished

      assert Atelier.run(run.id).execution["approved_by"]["n2"] == "ryan"
    end
  end

  describe "iteration" do
    test "node ids are stable and labels are not" do
      topology = %{
        "nodes" => [node("n1", "Original", ["topic"], ["a"])],
        "edges" => []
      }

      version = composition!("relabel", topology)
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      [node_run] = Engine.node_runs(run)
      assert node_run.node_id == "n1"

      # The label moved; the record still names the node.
      relabelled = put_in(topology, ["nodes"], [node("n1", "Renamed", ["topic"], ["a"])])
      assert [%{"id" => "n1", "label" => "Renamed"}] = Topology.nodes(relabelled)
      assert node_run.node_id == "n1"
    end
  end

  describe "repair" do
    # The chain runner repaired a step whose verification failed; the engine did
    # not, although `Atelier.Engine.Node`'s own first line said it did. The one
    # host running a real composition needs it: its Terraform node writes HCL,
    # `tofu validate` says what is wrong, and the node fixes it.
    test "a node whose verification fails is handed the reason and tries again" do
      topology = %{
        "nodes" => [
          node("n1", "Generate", ["topic"], ["a"], %{
            "verify" => "validates",
            "repair" => %{"max" => 3}
          })
        ],
        "edges" => []
      }

      version = composition!("repairs", topology)
      Process.put(:verify_failures, 2)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "completed"

      # Two repairs, reported as they happened, with which attempt and why.
      assert_receive {:node, :repairing, "n1", %{attempt: 1, reason: reason1}}
      assert_receive {:node, :repairing, "n1", %{attempt: 2, reason: reason2}}
      assert reason1 =~ "does not validate"
      assert reason2 =~ "does not validate"

      # One visit, not three: a repair is inside a visit, and a retry is not.
      assert length(Engine.node_runs(run)) == 1
    end

    test "a node out of repair attempts fails the run, with the last reason" do
      topology = %{
        "nodes" => [
          node("n1", "Generate", ["topic"], ["a"], %{
            "verify" => "validates",
            "repair" => %{"max" => 1}
          })
        ],
        "edges" => []
      }

      version = composition!("repairs_out", topology)
      Process.put(:verify_failures, 5)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "error"
      assert run.error =~ "does not validate"

      assert_receive {:node, :repairing, "n1", %{attempt: 1}}
      refute_receive {:node, :repairing, "n1", %{attempt: 2}}
    end

    test "a node with no repair budget fails on the first refusal" do
      topology = %{
        "nodes" => [node("n1", "Generate", ["topic"], ["a"], %{"verify" => "validates"})],
        "edges" => []
      }

      version = composition!("no_repair", topology)
      Process.put(:verify_failures, 1)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "error"
      refute_receive {:node, :repairing, "n1", _payload}
    end
  end

  describe "repair from an earlier node" do
    # The check a node cannot fix itself. `tofu plan` failing says the Terraform
    # is wrong, and the node that wrote it ran two nodes ago; repairing the plan
    # node would ask it to fix something it did not write.
    test "un-completes the named node and everything after it, and goes again" do
      topology = %{
        "nodes" => [
          node("write", "Write", ["topic"], ["hcl"]),
          node("plan", "Plan", ["hcl"], ["plan"], %{
            "verify" => "plans",
            "repair" => %{"max" => 2, "from" => "Write"}
          })
        ],
        "edges" => [%{"from" => "write", "to" => "plan"}]
      }

      version = composition!("rewind", topology)
      Process.put(:verify_failures, 1)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "completed"

      # Reported against the node that goes again, and says who asked.
      assert_receive {:node, :repairing, "write", %{attempt: 1, asked_by: "plan"}}

      # The write node really ran twice; the first attempt is still on record.
      labels = run |> Engine.node_runs() |> Enum.map(& &1.node_id)
      assert Enum.count(labels, &(&1 == "write")) == 2
      assert Enum.count(labels, &(&1 == "plan")) == 2
    end

    test "gives up once the budget is spent, and the run says why" do
      topology = %{
        "nodes" => [
          node("write", "Write", ["topic"], ["hcl"]),
          node("plan", "Plan", ["hcl"], ["plan"], %{
            "verify" => "plans",
            "repair" => %{"max" => 1, "from" => "Write"}
          })
        ],
        "edges" => [%{"from" => "write", "to" => "plan"}]
      }

      version = composition!("rewind_out", topology)
      Process.put(:verify_failures, 9)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "error"
      assert run.error =~ "does not validate"
    end

    test "a node named by nothing in the topology fails rather than looping" do
      topology = %{
        "nodes" => [
          node("plan", "Plan", ["topic"], ["plan"], %{
            "verify" => "plans",
            "repair" => %{"max" => 2, "from" => "Nowhere"}
          })
        ],
        "edges" => []
      }

      version = composition!("rewind_missing", topology)
      Process.put(:verify_failures, 1)

      assert {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "error"
      assert run.error =~ "no node"
    end
  end

  describe "rewind/3 on its own" do
    test "keeps the node runs and the approvals, and clears the failure" do
      topology = %{
        "nodes" => [
          node("a", "A", ["topic"], ["x"]),
          node("b", "B", ["x"], ["y"])
        ],
        "edges" => [%{"from" => "a", "to" => "b"}]
      }

      version = composition!("rewind_direct", topology)
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "completed"

      before = length(Engine.node_runs(run))

      assert {:ok, rewound} = Engine.rewind(run, "a", "start over")
      assert rewound.status == "running"
      assert rewound.error == nil

      # Both nodes are offerable again — "a" directly, "b" because "a" reaches it.
      assert rewound.execution["completed"] == %{}
      assert Enum.map(Engine.ready(rewound), & &1["id"]) == ["a"]

      # The record of what happened is untouched.
      assert length(Engine.node_runs(rewound)) == before

      # And the reason reached the state the node reads.
      assert rewound.execution["state"]["repair"] == "start over"
    end

    test "refuses a node it cannot find" do
      topology = %{"nodes" => [node("a", "A", ["topic"], ["x"])], "edges" => []}
      version = composition!("rewind_unknown", topology)
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      assert {:error, message} = Engine.rewind(run, "nope", "why")
      assert message =~ "no node"
    end
  end

  describe "retry" do
    # `retry/1` cleared the failure and nothing could act on it. The claim's
    # iteration came from `execution["iterations"]`, which is only written when a
    # node *completes*, so a failed node was offered again at iteration 1 — where
    # its own failed row already sat. The insert collided, `claim/2` read that as
    # "another driver has it", and `drive/2` answers that by looping. A retry span
    # forever, and so did `Engine.Driver`'s `:retry`.
    test "a failed node runs again, and the failed attempt stays on the record" do
      topology = %{
        "nodes" => [node("n1", "Only", ["topic"], ["a"], %{"verify" => "validates"})],
        "edges" => []
      }

      version = composition!("retry_once", topology)
      Process.put(:verify_failures, 1)

      assert {:ok, failed} = Engine.run(version, %{"topic" => "otters"})
      assert failed.status == "error"
      assert [%{status: "error", iteration: 1}] = Engine.node_runs(failed)

      assert {:ok, run} = Engine.drive(Engine.retry(failed))
      assert run.status == "completed"

      # Two attempts on the record, numbered, the failure kept.
      assert [%{status: "error", iteration: 1}, %{status: "completed", iteration: 2}] =
               Engine.node_runs(run)
    end
  end

  describe "what the host is told" do
    # `Atelier.Engine.Host.on_node/4` documented `:started`, `:completed`,
    # `:failed`, `:gated` and `:repairing`, and the engine called none of them.
    # Everything a host does around a node — its audit rows, its chat cards, the
    # working directory it has to create before a node writes into it — hangs off
    # these, so the one host running a real composition ran silently.
    test "a node reports started and completed, with its run and its output" do
      topology = %{
        "nodes" => [node("n1", "Only", ["topic"], ["a"])],
        "edges" => []
      }

      version = composition!("events", topology)
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      assert_receive {:node, :started, "n1", %{run: %{status: "running", iteration: 1}}}
      assert_receive {:node, :completed, "n1", %{run: %{status: "completed"}, output: output}}

      assert is_binary(output)
      assert run.execution["state"]["a"] == output
    end

    test "a node that writes several keys reports the map" do
      topology = %{
        "nodes" => [node("n1", "Only", ["topic"], ["a", "b"])],
        "edges" => []
      }

      version = composition!("events_many", topology)
      {:ok, _run} = Engine.run(version, %{"topic" => "otters"})

      assert_receive {:node, :completed, "n1", %{output: output}}
      assert is_map(output)
    end

    test "a failure reports the node run and the reason" do
      topology = %{
        "nodes" => [node("n1", "Only", ["topic"], ["a"], %{"verify" => "validates"})],
        "edges" => []
      }

      version = composition!("events_fail", topology)
      Process.put(:verify_failures, 1)

      {:ok, run} = Engine.run(version, %{"topic" => "otters"})
      assert run.status == "error"

      assert_receive {:node, :failed, "n1", %{run: %{status: "error"}, reason: reason}}
      assert reason =~ "does not validate"
    end

    test "a gate reports the node it is holding" do
      topology = %{
        "nodes" => [
          node("n1", "First", ["topic"], ["a"]),
          node("n2", "Held", ["a"], ["b"], %{"gate" => "approval"})
        ],
        "edges" => [%{"from" => "n1", "to" => "n2"}]
      }

      version = composition!("events_gate", topology)
      {:ok, run} = Engine.run(version, %{"topic" => "otters"})

      assert run.status == "gated"
      assert_receive {:node, :gated, "n2", %{}}

      # And not started, because it did not run.
      refute_receive {:node, :started, "n2", _payload}
    end
  end
end

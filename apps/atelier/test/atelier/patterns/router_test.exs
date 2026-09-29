defmodule Atelier.Patterns.RouterTest do
  @moduledoc """
  A router, end to end: authored, published, run, traced, diffed, asserted.

  The claim worth defending is the one no other pattern makes — the run takes
  one road and the others are *skipped*, recorded as such, and assertable. A
  router whose untaken branch merely stayed pending would look identical from
  the outside and be wrong in the way that matters: the run would never finish.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Engine
  alias Atelier.Patterns.Router
  alias Atelier.Test.Seed
  alias Atelier.Tests.Assertion

  @author Atelier.actor("ryan", permissions: [:view, :draft, :execute, :publish])
  @reviewer Atelier.actor("sam", permissions: [:view, :draft, :approve, :publish])

  setup do
    Seed.seed()
    :ok
  end

  # The classifier answers with whatever the test asked for; every other node
  # answers with its own label, so the run's state says which road ran. The
  # engine tells the runtime which node it is running, which is what lets a stub
  # answer differently per node without the test inspecting text.
  defp stub_answering(decision) do
    Atelier.Test.install_stub_runtime(
      content: fn _definition, _input, opts ->
        case Keyword.get(opts, :node_label) do
          "Classify" -> decision
          label -> "#{label} answered"
        end
      end
    )
  end

  defp authored do
    %{
      "decide" => %{
        "agent_key" => Seed.conversation_key(),
        "label" => "Classify",
        "writes" => "route",
        "prompt" => "decide"
      },
      "branches" => [
        %{
          "when" => %{"equals" => "refund"},
          "agent_key" => Seed.conversation_key(),
          "label" => "Refund",
          "writes" => ["refund"]
        },
        %{
          "when" => %{"equals" => "bug"},
          "agent_key" => Seed.conversation_key(),
          "label" => "Bug",
          "writes" => ["bug"]
        },
        %{
          "otherwise" => true,
          "agent_key" => Seed.conversation_key(),
          "label" => "Anything else",
          "writes" => ["general"]
        }
      ]
    }
  end

  defp publish!(key, authored \\ nil) do
    {:ok, composition, _draft} =
      Compositions.author(
        %{key: key, name: "Support", pattern: "router", authored: authored || authored()},
        @author
      )

    {:ok, request} = Atelier.propose(composition, @author, %{title: "Ship the router"})
    {:ok, request} = Atelier.approve(request, @reviewer)
    {:ok, _request} = Atelier.publish(request, @author)

    Compositions.active_version(key)
  end

  defp run!(version, decision) do
    stub_answering(decision)

    {:ok, run} =
      Engine.run(version, %{"messages" => [%{"role" => "user", "content" => "my order"}]},
        mode: :stubbed
      )

    run
  end

  defp label_of(version, id) do
    version.topology |> Topology.nodes() |> Enum.find(&(&1["id"] == id)) |> Map.get("label")
  end

  defp ran(version, run) do
    run |> Engine.node_runs() |> Enum.map(&label_of(version, &1.node_id))
  end

  describe "authoring and publishing" do
    test "one decision node, one edge per branch, and a condition on each" do
      version = publish!("router_shape")

      assert version.status == "published"
      assert length(Topology.nodes(version.topology)) == 4

      decision = Router.decision(version.topology)
      assert decision["label"] == "Classify"
      assert decision["writes"] == ["route"]

      # A branch says what it answers, and never what it is connected to.
      conditions = Router.branches(version.topology) |> Enum.map(fn {_node, when_} -> when_ end)

      assert %{"key" => "route", "equals" => "refund"} in conditions
      assert %{"otherwise" => true} in conditions
    end

    test "an arrangement that is not a router is refused before it is stored" do
      one_branch = %{
        "decide" => %{"agent_key" => Seed.conversation_key(), "writes" => "route"},
        "branches" => [%{"otherwise" => true, "agent_key" => Seed.conversation_key()}]
      }

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "router_thin", pattern: "router", authored: one_branch},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "at least two branches"))
    end

    test "a branch that reads another branch is refused" do
      # The rule the universal ones cannot express: reading a sibling *is* fed,
      # by a node that will not have run.
      crossed = %{
        "decide" => %{"agent_key" => Seed.conversation_key(), "writes" => "route"},
        "branches" => [
          %{
            "when" => %{"equals" => "a"},
            "agent_key" => Seed.conversation_key(),
            "label" => "A",
            "writes" => ["a_out"]
          },
          %{
            "otherwise" => true,
            "agent_key" => Seed.conversation_key(),
            "label" => "B",
            "reads" => ["a_out"],
            "writes" => ["b_out"]
          }
        ]
      }

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "router_crossed", pattern: "router", authored: crossed},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "alternative branches"))
    end
  end

  describe "running it" do
    test "takes the branch the decision matched, and skips the others" do
      version = publish!("router_run")
      run = run!(version, "refund")

      assert run.status == "completed"
      assert ran(version, run) == ["Classify", "Refund"]

      # The roads not taken are answered, not pending. This is the whole claim.
      skipped = Engine.skipped(run) |> Map.keys() |> Enum.map(&label_of(version, &1))
      assert Enum.sort(skipped) == ["Anything else", "Bug"]

      assert Map.has_key?(run.execution["state"], "refund")
      refute Map.has_key?(run.execution["state"], "bug")
    end

    test "a decision nothing matches takes the default branch" do
      version = publish!("router_default")
      run = run!(version, "something nobody planned for")

      assert run.status == "completed"
      assert ran(version, run) == ["Classify", "Anything else"]
    end

    test "matching is forgiving, because the value came from a model" do
      version = publish!("router_casing")
      run = run!(version, "  Refund\n")

      assert ran(version, run) == ["Classify", "Refund"]
    end
  end

  describe "the trace and the assertions" do
    test "every node that ran left a trace, and the path is assertable" do
      enable_observability([:capture])

      version = publish!("router_trace")
      run = run!(version, "bug")
      Atelier.Test.flush_traces()

      traces = Atelier.composition_run_traces(run.id)
      assert length(traces) == 2, "one trace per node that ran, and none for the skipped ones"

      assert pass?(run, "path_was", %{"nodes" => ["Classify", "Bug"]})
      assert pass?(run, "node_completed", %{"name" => "Bug"})

      # The claim a router exists to make, and the one no other pattern can.
      assert pass?(run, "node_not_run", %{"name" => "Refund"})
      assert pass?(run, "node_not_run", %{"name" => "Anything else"})
      refute pass?(run, "node_completed", %{"name" => "Refund"})
    end
  end

  describe "changing one" do
    test "a branch added to the draft shows in the diff, by name and condition" do
      version = publish!("router_diff")
      composition = Compositions.get("router_diff")
      {:ok, draft} = Compositions.open_draft(composition, @author)

      decision = Router.decision(version.topology)["id"]

      added =
        Compositions.edit("router", Compositions.authored(draft), :add, %{
          "agent_key" => Seed.conversation_key(),
          "label" => "Billing"
        })

      billing = added |> Topology.nodes() |> List.last() |> Map.get("id")

      settled =
        Compositions.edit("router", added, :settings, %{
          "position" => length(Topology.nodes(added)),
          "label" => "Billing",
          "reads" => "route",
          "writes" => "billing"
        })

      connected =
        Compositions.edit("router", settled, :connect, %{
          "from" => decision,
          "to" => billing,
          "condition" => "equals",
          "condition_key" => "route",
          "condition_value" => "billing"
        })

      {:ok, draft} = Compositions.save_draft(draft, connected, @author)

      changes = Compositions.diff("router", version.topology, draft.topology)

      assert Enum.any?(changes, &(&1 == "node added: Billing"))
      assert Enum.any?(changes, &(&1 =~ "edge added" and &1 =~ "Billing" and &1 =~ "equals"))

      # And the new branch is a branch: the router still validates, with four.
      assert length(Router.branches(draft.topology)) == 4
    end
  end

  defp pass?(run, kind, config) do
    %{"tier" => "structural", "kind" => kind, "config" => config}
    |> Assertion.evaluate(run)
    |> Map.get("outcome") == "pass"
  end
end

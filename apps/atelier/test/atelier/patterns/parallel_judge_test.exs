defmodule Atelier.Patterns.ParallelJudgeTest do
  @moduledoc """
  Parallel-and-judge, end to end: authored, published, run, traced, diffed,
  asserted.

  The claim this pattern makes and no other does is that the workers run *at
  once* and the judge waits for all of them. The path assertion that matters is
  therefore `node_before` rather than `path_was`: two branches that run
  concurrently have no order between them, and a test that pinned one would be
  asserting a scheduling accident.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Engine
  alias Atelier.Patterns.ParallelJudge
  alias Atelier.Test.Seed
  alias Atelier.Tests.Assertion

  @author Atelier.actor("ryan", permissions: [:view, :draft, :execute, :publish])
  @reviewer Atelier.actor("sam", permissions: [:view, :draft, :approve, :publish])

  setup do
    Seed.seed()

    Atelier.Test.install_stub_runtime(
      content: fn _definition, _input, opts ->
        "#{Keyword.get(opts, :node_label)} answered"
      end
    )

    :ok
  end

  defp authored do
    %{
      "brief" => %{"agent_key" => Seed.conversation_key(), "label" => "Brief"},
      "workers" => [
        %{"agent_key" => Seed.conversation_key(), "label" => "Formal"},
        %{"agent_key" => Seed.conversation_key(), "label" => "Plain"},
        %{"agent_key" => Seed.conversation_key(), "label" => "Blunt"}
      ],
      "judge" => %{"agent_key" => Seed.conversation_key(), "label" => "Judge"}
    }
  end

  defp publish!(key, authored \\ nil) do
    {:ok, composition, _draft} =
      Compositions.author(
        %{
          key: key,
          name: "Drafting",
          pattern: "parallel_judge",
          authored: authored || authored()
        },
        @author
      )

    {:ok, request} = Atelier.propose(composition, @author, %{title: "Ship it"})
    {:ok, request} = Atelier.approve(request, @reviewer)
    {:ok, _request} = Atelier.publish(request, @author)

    Compositions.active_version(key)
  end

  defp label_of(version, id) do
    version.topology |> Topology.nodes() |> Enum.find(&(&1["id"] == id)) |> Map.get("label")
  end

  defp ran(version, run) do
    run |> Engine.node_runs() |> Enum.map(&label_of(version, &1.node_id))
  end

  describe "authoring and publishing" do
    test "the brief fans out, the judge joins, and nobody wrote an edge" do
      version = publish!("pj_shape")

      assert length(Topology.nodes(version.topology)) == 5

      workers = ParallelJudge.workers(version.topology) |> Enum.map(& &1["label"])
      assert Enum.sort(workers) == ["Blunt", "Formal", "Plain"]

      judge = ParallelJudge.judge(version.topology)
      assert judge["label"] == "Judge"

      # Each worker writes its own key, which is what keeps three concurrent
      # nodes from racing — and what the topology rules refuse if it is not so.
      writes = Enum.flat_map(ParallelJudge.workers(version.topology), & &1["writes"])
      assert length(Enum.uniq(writes)) == 3

      # And the judge reads all of them.
      assert Enum.sort(judge["reads"]) == Enum.sort(writes)
    end

    test "one worker is refused: that is a chain with a ceremony" do
      thin = %{
        "workers" => [%{"agent_key" => Seed.conversation_key(), "label" => "Only"}],
        "judge" => %{"agent_key" => Seed.conversation_key(), "label" => "Judge"}
      }

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "pj_thin", pattern: "parallel_judge", authored: thin},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "at least two workers"))
    end

    test "a judge that reads only some of the workers is refused" do
      # The rule the universal ones cannot express: reading less than you are
      # given is legal everywhere else, and here it means a draft nobody judged.
      partial = %{
        "workers" => [
          %{"agent_key" => Seed.conversation_key(), "label" => "A", "writes" => ["a"]},
          %{"agent_key" => Seed.conversation_key(), "label" => "B", "writes" => ["b"]}
        ],
        "judge" => %{"agent_key" => Seed.conversation_key(), "label" => "Judge", "reads" => ["a"]}
      }

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "pj_partial", pattern: "parallel_judge", authored: partial},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "does not read" and &1 =~ "\"b\""))
    end
  end

  describe "running it" do
    test "every worker runs, the judge waits, and it names them as predecessors" do
      version = publish!("pj_run")

      {:ok, run} =
        Engine.run(version, %{"messages" => [%{"role" => "user", "content" => "otters"}]},
          mode: :stubbed,
          max_concurrency: 3
        )

      assert run.status == "completed"
      assert length(Engine.node_runs(run)) == 5
      assert Engine.skipped(run) == %{}

      # The judge ran last and knows what fed it. Three predecessor runs is the
      # structural proof that the join waited rather than firing on the first.
      judge_run = Enum.find(Engine.node_runs(run), &(label_of(version, &1.node_id) == "Judge"))
      assert length(judge_run.predecessor_run_ids) == 3

      state = run.execution["state"]
      assert Map.has_key?(state, "verdict")
      assert Enum.count(state, fn {key, _value} -> String.starts_with?(key, "answer_") end) == 3
    end

    test "a fan-out runs inside the sandbox, which is what makes it testable at all" do
      version = publish!("pj_sandbox")

      {:ok, run} =
        Engine.run(version, %{"messages" => []}, mode: :stubbed, max_concurrency: 3)

      assert run.status == "completed"
      assert length(Engine.node_runs(run)) == 5
    end
  end

  describe "the trace and the assertions" do
    test "every node traced, and the order asserted the way a fan-out allows" do
      enable_observability([:capture])
      version = publish!("pj_trace")

      {:ok, run} = Engine.run(version, %{"messages" => []}, mode: :stubbed)
      Atelier.Test.flush_traces()

      assert length(Atelier.composition_run_traces(run.id)) == 5

      # Ordering without pinning the path: the brief is before every worker and
      # every worker is before the judge. `path_was` would be asserting which of
      # three concurrent nodes happened to finish first.
      for worker <- ["Formal", "Plain", "Blunt"] do
        assert pass?(run, "node_before", %{"first" => "Brief", "then" => worker})
        assert pass?(run, "node_before", %{"first" => worker, "then" => "Judge"})
      end

      assert pass?(run, "node_completed", %{"name" => "Judge"})
      assert pass?(run, "node_attempts_at_most", %{"name" => "Judge", "max" => 1})
    end
  end

  describe "changing one" do
    test "a worker removed shows in the diff, with the edges it took with it" do
      version = publish!("pj_diff")
      composition = Compositions.get("pj_diff")
      {:ok, draft} = Compositions.open_draft(composition, @author)

      topology = Compositions.authored(draft)
      blunt = Enum.find_index(Topology.nodes(topology), &(&1["label"] == "Blunt"))

      removed = Compositions.edit("parallel_judge", topology, :remove, %{"position" => blunt + 1})

      # The judge still reads a key nobody writes now, so this is refused —
      # which is the pattern earning its keep: removing a worker means telling
      # the judge it has one fewer draft to read.
      assert {:error, {:illegal_topology, _problems}} =
               Compositions.save_draft(draft, removed, @author)

      judge = Enum.find_index(Topology.nodes(removed), &(&1["label"] == "Judge"))

      retold =
        Compositions.edit("parallel_judge", removed, :settings, %{
          "position" => judge + 1,
          "label" => "Judge",
          "reads" => "answer_1, answer_2",
          "writes" => "verdict"
        })

      {:ok, draft} = Compositions.save_draft(draft, retold, @author)

      changes = Compositions.diff("parallel_judge", version.topology, draft.topology)

      assert "node removed: Blunt" in changes
      assert Enum.any?(changes, &(&1 =~ "edge removed" and &1 =~ "Blunt"))
    end
  end

  defp pass?(run, kind, config) do
    %{"tier" => "structural", "kind" => kind, "config" => config}
    |> Assertion.evaluate(run)
    |> Map.get("outcome") == "pass"
  end
end

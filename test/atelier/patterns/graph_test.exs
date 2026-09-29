defmodule Atelier.Patterns.GraphTest do
  @moduledoc """
  A graph, end to end: authored, published, run, traced, diffed, asserted.

  The graph is the escape hatch — it allows every shape the engine can run — so
  what is worth defending is the *little* it refuses, and that an arrangement no
  other pattern names still runs, traces and asserts like one that does.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
  alias Atelier.Engine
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

  defp node(id, label, reads, writes) do
    %{
      "id" => id,
      "label" => label,
      "agent_key" => Seed.conversation_key(),
      "reads" => reads,
      "writes" => writes
    }
  end

  # A diamond: one node in, two independent middles, one node out. Not a
  # parallel-and-judge — the two middles do different work rather than the same
  # work twice — and not a router, because both run.
  defp authored do
    %{
      "nodes" => [
        node("n1", "Read", ["messages"], ["ticket"]),
        node("n2", "Sentiment", ["ticket"], ["mood"]),
        node("n3", "History", ["ticket"], ["past"]),
        node("n4", "Reply", ["mood", "past"], ["reply"])
      ],
      "edges" => [
        %{"from" => "n1", "to" => "n2"},
        %{"from" => "n1", "to" => "n3"},
        %{"from" => "n2", "to" => "n4"},
        %{"from" => "n3", "to" => "n4"}
      ]
    }
  end

  defp publish!(key, authored \\ nil) do
    {:ok, composition, _draft} =
      Compositions.author(
        %{key: key, name: "Triage", pattern: "graph", authored: authored || authored()},
        @author
      )

    {:ok, request} = Atelier.propose(composition, @author, %{title: "Ship the graph"})
    {:ok, request} = Atelier.approve(request, @reviewer)
    {:ok, _request} = Atelier.publish(request, @author)

    Compositions.active_version(key)
  end

  defp label_of(version, id) do
    version.topology |> Topology.nodes() |> Enum.find(&(&1["id"] == id)) |> Map.get("label")
  end

  describe "authoring and publishing" do
    test "what was written is what is stored, plus the ids it did not have" do
      version = publish!("graph_shape")

      assert Enum.map(Topology.nodes(version.topology), & &1["label"]) ==
               ["Read", "Sentiment", "History", "Reply"]

      assert length(Topology.edges(version.topology)) == 4

      # A node declares its own reads and writes here: the shape is
      # unconstrained, so nothing can be inferred from a position.
      reply = Enum.find(Topology.nodes(version.topology), &(&1["label"] == "Reply"))
      assert Enum.sort(reply["reads"]) == ["mood", "past"]
    end

    test "a node connected to nothing is refused: it is an edge somebody forgot" do
      orphan =
        Map.update!(authored(), "nodes", &(&1 ++ [node("n5", "Orphan", [], ["nothing"])]))

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "graph_orphan", pattern: "graph", authored: orphan},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "Orphan" and &1 =~ "connected to nothing"))
    end

    test "a node behind a cycle is refused: it has edges in and still never runs" do
      # Not an orphan — it has an edge in — and not caught by the entry rule,
      # because the graph does have somewhere to start. Nothing that starts
      # reaches it, and without this nothing would say so.
      stranded =
        authored()
        |> Map.update!("nodes", fn nodes ->
          nodes ++ [node("n5", "Loop A", ["reply"], ["a"]), node("n6", "Loop B", ["a"], ["b"])]
        end)
        |> Map.update!("edges", fn edges ->
          edges ++ [%{"from" => "n5", "to" => "n6"}, %{"from" => "n6", "to" => "n5"}]
        end)

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "graph_stranded", pattern: "graph", authored: stranded},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "cannot be reached"))
    end

    test "a graph with nowhere to start is refused" do
      loop = %{
        "nodes" => [node("a", "A", ["b_out"], ["a_out"]), node("b", "B", ["a_out"], ["b_out"])],
        "edges" => [%{"from" => "a", "to" => "b"}, %{"from" => "b", "to" => "a"}]
      }

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "graph_loop", pattern: "graph", authored: loop},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "somewhere to start"))
    end

    test "two concurrent nodes writing one key is refused by the universal rule" do
      racing =
        Map.update!(authored(), "nodes", fn nodes ->
          Enum.map(nodes, fn
            %{"id" => "n3"} = node -> Map.put(node, "writes", ["mood"])
            node -> node
          end)
        end)

      assert {:error, {:illegal_topology, problems}} =
               Compositions.author(
                 %{key: "graph_race", pattern: "graph", authored: racing},
                 @author
               )

      assert Enum.any?(problems, &(&1 =~ "at the same time" and &1 =~ "mood"))
    end
  end

  describe "running it" do
    test "the diamond fans out and joins, and nothing is skipped" do
      version = publish!("graph_run")

      {:ok, run} =
        Engine.run(version, %{"messages" => [%{"role" => "user", "content" => "help"}]},
          mode: :stubbed,
          max_concurrency: 2
        )

      assert run.status == "completed"
      assert length(Engine.node_runs(run)) == 4
      assert Engine.skipped(run) == %{}

      reply = Enum.find(Engine.node_runs(run), &(label_of(version, &1.node_id) == "Reply"))
      assert length(reply.predecessor_run_ids) == 2

      assert Map.has_key?(run.execution["state"], "reply")
    end
  end

  describe "the trace and the assertions" do
    test "every node traced, and the order asserted where there is one" do
      enable_observability([:capture])
      version = publish!("graph_trace")

      {:ok, run} = Engine.run(version, %{"messages" => []}, mode: :stubbed)
      Atelier.Test.flush_traces()

      assert length(Atelier.composition_run_traces(run.id)) == 4

      assert pass?(run, "node_completed", %{"name" => "Reply"})
      assert pass?(run, "node_before", %{"first" => "Read", "then" => "Sentiment"})
      assert pass?(run, "node_before", %{"first" => "History", "then" => "Reply"})

      # The two middles have no order between them, and a case that pinned one
      # would be asserting which of two concurrent nodes happened to finish
      # first. `path_was` is the wrong tool here and `node_before` is the right
      # one — which is why both exist.
      refute pass?(run, "node_before", %{"first" => "Sentiment", "then" => "History"}) and
               pass?(run, "node_before", %{"first" => "History", "then" => "Sentiment"})
    end
  end

  describe "changing one" do
    test "an edge added and a node relabelled both show in the diff" do
      version = publish!("graph_diff")
      composition = Compositions.get("graph_diff")
      {:ok, draft} = Compositions.open_draft(composition, @author)

      topology = Compositions.authored(draft)

      connected =
        Compositions.edit("graph", topology, :connect, %{"from" => "n1", "to" => "n4"})

      relabelled =
        Compositions.edit("graph", connected, :settings, %{
          "position" => 2,
          "label" => "Mood",
          "reads" => "ticket",
          "writes" => "mood"
        })

      {:ok, draft} = Compositions.save_draft(draft, relabelled, @author)

      changes = Compositions.diff("graph", version.topology, draft.topology)

      # A relabelling is not a change to the arrangement, and the diff says so by
      # not mentioning it: the id is the identity, and the node is the same node.
      assert Enum.any?(changes, &(&1 =~ "edge added"))
      refute Enum.any?(changes, &(&1 =~ "node added" or &1 =~ "node removed"))

      assert Enum.find(Topology.nodes(draft.topology), &(&1["id"] == "n2"))["label"] == "Mood"
    end
  end

  defp pass?(run, kind, config) do
    %{"tier" => "structural", "kind" => kind, "config" => config}
    |> Assertion.evaluate(run)
    |> Map.get("outcome") == "pass"
  end
end

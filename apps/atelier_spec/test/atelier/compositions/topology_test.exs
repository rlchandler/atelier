defmodule Atelier.Compositions.TopologyTest do
  @moduledoc """
  The rules a topology has to satisfy, checked when a version is created
  rather than when a run reaches a bad node.

  These are the prototype's assertions from item 2.0, rebuilt against the real
  module.
  """

  use ExUnit.Case, async: true

  alias Atelier.Compositions.Topology

  defp node(id, label, reads, writes),
    do: %{"id" => id, "label" => label, "reads" => reads, "writes" => writes}

  defp edge(from, to), do: %{"from" => from, "to" => to}

  defp chain do
    %{
      "nodes" => [
        node("n1", "Outline", ["brief"], ["outline"]),
        node("n2", "Draft", ["outline"], ["draft"]),
        node("n3", "Polish", ["draft"], ["final"])
      ],
      "edges" => [edge("n1", "n2"), edge("n2", "n3")]
    }
  end

  defp parallel_and_judge do
    %{
      "nodes" => [
        node("n1", "Brief", ["topic"], ["brief"]),
        node("n2", "Writer A", ["brief"], ["draft_a"]),
        node("n3", "Writer B", ["brief"], ["draft_b"]),
        node("n4", "Judge", ["draft_a", "draft_b"], ["winner"])
      ],
      "edges" => [edge("n1", "n2"), edge("n1", "n3"), edge("n2", "n4"), edge("n3", "n4")]
    }
  end

  describe "node ids" do
    test "are unique" do
      ids = for _ <- 1..200, do: Topology.node_id()
      assert length(Enum.uniq(ids)) == 200
    end

    test "are readable in a trace" do
      assert "n_" <> rest = Topology.node_id()
      assert String.length(rest) == 16
    end
  end

  describe "shape" do
    test "entry nodes are the ones nothing points at" do
      assert [%{"id" => "n1"}] = Topology.entry_nodes(parallel_and_judge())
    end

    test "predecessors and successors read the edges" do
      t = parallel_and_judge()

      assert Topology.predecessors(t, "n4") == ["n2", "n3"]
      assert Topology.successors(t, "n1") == ["n2", "n3"]
      assert Topology.predecessors(t, "n1") == []
    end
  end

  describe "reachability" do
    test "follows edges forwards only" do
      t = chain()

      assert Topology.reaches?(t, "n1", "n3")
      refute Topology.reaches?(t, "n3", "n1")
    end

    test "terminates on a cycle" do
      # A reflection loop is cyclic, and the naive successor recursion this
      # replaced would not come back from this call.
      loop = %{
        "nodes" => [
          node("n1", "Write", [], ["draft"]),
          node("n2", "Critique", ["draft"], ["note"])
        ],
        "edges" => [edge("n1", "n2"), edge("n2", "n1")]
      }

      assert Topology.reaches?(loop, "n1", "n2")
      assert Topology.reaches?(loop, "n2", "n1")
      refute Topology.reaches?(loop, "n1", "nowhere")
    end

    test "two nodes are concurrent when neither reaches the other" do
      t = parallel_and_judge()

      assert Topology.concurrent?(t, "n2", "n3")
      refute Topology.concurrent?(t, "n1", "n4")
    end
  end

  describe "problems" do
    test "a legal topology has none" do
      assert Topology.problems(parallel_and_judge(), ["topic"]) == []
      assert Topology.problems(chain(), ["brief"]) == []
    end

    test "an edge naming a node that is not there" do
      t = update_in(chain()["edges"], &[edge("n1", "ghost") | &1])

      assert ["an edge names \"ghost\"" <> _] = Topology.problems(t, ["brief"])
    end

    test "two concurrent nodes writing the same key" do
      t =
        update_in(parallel_and_judge()["nodes"], fn nodes ->
          Enum.map(nodes, fn
            %{"id" => id} = n when id in ["n2", "n3"] -> %{n | "writes" => ["draft"]}
            n -> n
          end)
        end)

      assert [problem] = Enum.filter(Topology.problems(t, ["topic"]), &(&1 =~ "same time"))
      assert problem =~ "Writer A"
      assert problem =~ "Writer B"
      assert problem =~ "draft"
    end

    test "nodes in a line may reuse a write key, because they never race" do
      t = update_in(chain()["nodes"], &Enum.map(&1, fn n -> %{n | "writes" => ["text"]} end))

      # Only the reads complain; the shared write key is legal.
      refute Enum.any?(Topology.problems(t, ["brief"]), &(&1 =~ "same time"))
    end

    test "a read nothing upstream writes" do
      t =
        update_in(chain()["nodes"], fn [first | rest] ->
          [%{first | "reads" => ["absent"]} | rest]
        end)

      assert ["Outline reads \"absent\"" <> _] = Topology.problems(t, [])
    end

    test "a read the run's input supplies is fine" do
      assert Topology.problems(chain(), ["brief"]) == []
    end
  end
end

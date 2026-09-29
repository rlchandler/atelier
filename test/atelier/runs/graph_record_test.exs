defmodule Atelier.Runs.GraphRecordTest do
  @moduledoc """
  A run record can describe a graph, which is the thing the old columns could
  not do.

  `iteration` said where a run sat in a line, and `parent_run_id` said it
  had one parent. Neither can express a join node waiting on two predecessors,
  or a loop reaching the same node a second time. These assert that the record
  now can — before anything writes one, so item 2.5's engine has something to
  be wrong against.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Schema.Run
  alias Atelier.Schema.Trace

  setup do
    Atelier.Test.Seed.seed()
    %{agent: Atelier.agent(Atelier.Test.Seed.conversation_key())}
  end

  # The subject is beside the point here — `composition` arrives in item 2.4.
  # What is under test is that a run can say which node it was and what it
  # waited for.
  defp insert!(agent, attrs) do
    %Run{}
    |> Run.changeset(
      Map.merge(
        %{
          subject: "agent",
          agent_id: agent.id,
          status: "completed",
          mode: "stubbed",
          request: %{},
          seq: System.unique_integer([:positive])
        },
        attrs
      )
    )
    |> Atelier.TestRepo.insert!()
  end

  describe "a run is a node in a graph" do
    test "a join node names every run it waited for", %{agent: agent} do
      left = insert!(agent, %{node_id: "n_left", iteration: 1})
      right = insert!(agent, %{node_id: "n_right", iteration: 1})

      join =
        insert!(agent, %{
          node_id: "n_join",
          iteration: 1,
          predecessor_run_ids: [left.id, right.id]
        })

      reloaded = Atelier.TestRepo.get!(Run, join.id)

      # Two predecessors. `parent_run_id` holds one thing and so could never
      # have said this.
      assert Enum.sort(reloaded.predecessor_run_ids) == Enum.sort([left.id, right.id])
    end

    test "a node reached twice is two runs, distinguished by iteration", %{agent: agent} do
      first = insert!(agent, %{node_id: "n_critique", iteration: 1})
      second = insert!(agent, %{node_id: "n_critique", iteration: 2})

      assert first.node_id == second.node_id
      assert first.iteration == 1
      assert second.iteration == 2
      refute first.id == second.id
    end

    test "predecessors default to none rather than to nil", %{agent: agent} do
      assert insert!(agent, %{node_id: "n_first", iteration: 1}).predecessor_run_ids == []
    end

    test "a run that belongs to no composition carries no node", %{agent: agent} do
      run = insert!(agent, %{})

      assert is_nil(run.node_id)
      assert is_nil(run.iteration)
    end
  end

  describe "a trace records the same shape" do
    test "it names the composition run, the node and the visit" do
      trace =
        %Trace{}
        |> Trace.changeset(%{
          id: Ecto.UUID.generate(),
          agent_id: "a-1",
          agent_key: "writer",
          kind: "composition",
          status: "completed",
          composition_run_id: Ecto.UUID.generate(),
          node_id: "n_write",
          iteration: 2,
          node_label: "Write"
        })
        |> Atelier.TestRepo.insert!()

      reloaded = Atelier.TestRepo.get!(Trace, trace.id)

      assert reloaded.node_id == "n_write"
      assert reloaded.iteration == 2

      # The label is copied, so the trace still reads after the node is
      # relabelled or its composition version is gone.
      assert reloaded.node_label == "Write"
    end
  end
end

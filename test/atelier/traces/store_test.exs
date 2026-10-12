defmodule Atelier.TracesStoreTest do
  @moduledoc """
  The trace store: filters generated from the host's correlation declaration,
  the delegation tree, export, retention, and the Collector's write path.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Test, as: T

  describe "listing" do
    test "filters by any declared correlation field, cast to its type" do
      run_id = Ecto.UUID.generate()
      mine = T.insert_trace(%{kind: "a", run_id: run_id, oban_job_id: 42})
      _other = T.insert_trace(%{kind: "b"})

      assert [%{id: id}] = Atelier.traces(filter: [run_id: run_id])
      assert id == mine.id
      assert [%{id: ^id}] = Atelier.traces(filter: [oban_job_id: "42"])
      assert Atelier.traces(filter: [oban_job_id: 7]) == []
      # An undeclared field is ignored rather than matching nothing.
      assert length(Atelier.traces(filter: [pizza: 1])) == 2
    end

    test "scopes to an agent, and lists the kinds present" do
      T.insert_trace(%{kind: "chat", agent_key: "conversation"})
      T.insert_trace(%{kind: "plan", agent_key: "infra_build:run-plan"})

      assert [%{kind: "chat"}] = Atelier.traces(agent_key: "conversation")
      assert Atelier.trace_kinds() == ["chat", "plan"]
      assert Atelier.trace_kinds(agent_key: "conversation") == ["chat"]
    end
  end

  describe "the trace tree" do
    test "child_traces/1 finds what a trace delegated to" do
      parent = T.insert_trace()
      child = T.insert_trace(%{parent_trace_id: parent.id, delegated: true})
      _unrelated = T.insert_trace()

      assert Enum.map(Atelier.child_traces(parent.id), & &1.id) == [child.id]
    end

    test "usage keeps a parent's own cost separate from its children's" do
      parent = T.insert_trace(%{token_usage: %{"input" => 100, "output" => 20}})

      _child =
        T.insert_trace(%{
          parent_trace_id: parent.id,
          token_usage: %{"input" => 900, "output" => 300}
        })

      usage = Atelier.trace_usage(parent)
      assert usage.own == %{"input" => 100, "output" => 20}
      assert usage.delegated == %{"input" => 900, "output" => 300}
      assert usage.total == %{"input" => 1000, "output" => 320}
    end
  end

  describe "the Collector" do
    test "assigns seq per trace, rolls up the trace, and records what it learns" do
      trace_id = Ecto.UUID.generate()

      alias Atelier.Traces.Capture

      Capture.emit(trace_id, "trace_started", %{
        "trace" => %{
          "agent_id" => "a",
          "agent_key" => "conversation",
          "kind" => "chat",
          "oban_job_id" => 9
        }
      })

      Capture.emit(trace_id, "llm_interaction", %{
        "request" => %{"provider" => "grok", "model" => "grok-4.3"},
        "response" => %{"content" => "hi"}
      })

      Capture.emit(trace_id, "token_usage", %{"input" => 3, "output" => 4})
      Capture.finish(trace_id, %{})
      T.flush_traces()

      trace = Atelier.trace(trace_id)
      assert trace.agent_key == "conversation"
      assert trace.oban_job_id == 9
      assert trace.provider == "grok" and trace.model == "grok-4.3"
      assert trace.status == "completed"
      assert trace.interaction_count == 1
      assert trace.token_usage == %{"input" => 3, "output" => 4}
      assert Enum.map(Atelier.trace_events(trace_id), & &1.seq) == [0, 1, 2, 3]
    end

    test "a trace's usage is every model call's, however many batches they arrived in" do
      # Each batch used to set the trace's usage to its own sum, so a trace
      # whose calls were flushed apart reported only the last batch's.
      alias Atelier.Traces.Capture

      trace_id = Ecto.UUID.generate()

      Capture.emit(trace_id, "trace_started", %{"trace" => %{"agent_id" => "a", "kind" => "chat"}})

      Capture.emit(trace_id, "token_usage", %{"input" => 100, "output" => 10})
      T.flush_traces()
      Capture.emit(trace_id, "token_usage", %{"input" => 200, "output" => 20})
      Capture.emit(trace_id, "token_usage", %{"input" => 300, "output" => 30})
      T.flush_traces()
      Capture.emit(trace_id, "llm_message", %{"role" => "assistant", "content" => "done"})
      Capture.finish(trace_id, %{})
      T.flush_traces()

      assert Atelier.trace(trace_id).token_usage == %{"input" => 600, "output" => 60}
    end

    test "a restarted Collector continues a live trace's seq instead of colliding" do
      # The counters are in memory and `seq` is unique per trace in the database,
      # so a Collector that restarts mid-trace used to start back at 0, violate
      # the index, and fail the transaction — taking every other trace's events
      # in that batch down with it. It asks the database now.
      alias Atelier.Traces.Capture

      trace_id = Ecto.UUID.generate()

      Capture.emit(trace_id, "trace_started", %{"trace" => %{"agent_id" => "a", "kind" => "chat"}})

      Capture.emit(trace_id, "llm_message", %{"role" => "user", "content" => "one"})
      T.flush_traces()

      restart_collector!()

      Capture.emit(trace_id, "llm_message", %{"role" => "assistant", "content" => "two"})
      T.flush_traces()

      assert Enum.map(Atelier.trace_events(trace_id), & &1.seq) == [0, 1, 2]
    end

    test "seq keeps counting across a flush, so a pending batch is not re-numbered" do
      alias Atelier.Traces.Capture

      trace_id = Ecto.UUID.generate()

      Capture.emit(trace_id, "trace_started", %{"trace" => %{"agent_id" => "a", "kind" => "chat"}})

      T.flush_traces()
      Capture.emit(trace_id, "llm_message", %{"role" => "user", "content" => "one"})
      Capture.emit(trace_id, "llm_message", %{"role" => "assistant", "content" => "two"})
      T.flush_traces()

      assert Enum.map(Atelier.trace_events(trace_id), & &1.seq) == [0, 1, 2]
    end

    test "a second trace_started is refused even after the counter is gone" do
      # The duplicate guard read the in-memory counters, so a restart or an
      # eviction made it answer "no trace yet" about a trace that had one.
      alias Atelier.Traces.Capture

      trace_id = Ecto.UUID.generate()

      Capture.emit(trace_id, "trace_started", %{"trace" => %{"agent_id" => "a", "kind" => "chat"}})

      T.flush_traces()

      restart_collector!()

      Capture.emit(trace_id, "trace_started", %{"trace" => %{"agent_id" => "a", "kind" => "chat"}})

      T.flush_traces()

      assert Enum.map(Atelier.trace_events(trace_id), & &1.type) == ["trace_started"]
    end

    test "one unwritable event costs one event, not the batch it arrived in" do
      # `write_batch/1` is a single transaction, so a batch used to be all or
      # nothing: fifty events from forty healthy traces lost to one bad row.
      alias Atelier.Traces.Collector

      good = Ecto.UUID.generate()
      other = Ecto.UUID.generate()

      # A type no schema accepts is the cheapest way to make exactly one row
      # unwritable while its neighbours are fine.
      Collector.record(%{trace_id: good, type: "llm_message", payload: %{"content" => "a"}})
      Collector.record(%{trace_id: other, type: "not_a_type", payload: %{}})
      Collector.record(%{trace_id: other, type: "llm_message", payload: %{"content" => "b"}})
      T.flush_traces()

      assert Enum.map(Atelier.trace_events(good), & &1.type) == ["llm_message"]
      assert Enum.map(Atelier.trace_events(other), & &1.type) == ["llm_message"]
    end

    # Losing the process is the only way to lose the counters, which is the
    # state a restart leaves behind.
    defp restart_collector! do
      pid = Process.whereis(Atelier.Traces.Collector)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 1_000

      wait_for_collector()
    end

    defp wait_for_collector(tries \\ 100) do
      cond do
        is_pid(Process.whereis(Atelier.Traces.Collector)) ->
          :ok

        tries == 0 ->
          flunk("the Collector did not come back")

        true ->
          Process.sleep(10)
          wait_for_collector(tries - 1)
      end
    end
  end

  describe "export and retention" do
    test "exports a trace with its events, and prunes by age" do
      {trace, _event} = captured_interaction()

      assert {:ok, %{format: 2, trace: %{id: id}, events: [%{type: "llm_interaction"}]}} =
               Atelier.export_trace(trace.id)

      assert id == trace.id

      assert {0, _} = Atelier.prune_traces(1)

      ten_days_ago = DateTime.add(DateTime.utc_now(), -10 * 86_400, :second)

      Atelier.TestRepo.update_all(Atelier.Schema.Trace, set: [inserted_at: ten_days_ago])

      assert {1, _} = Atelier.prune_traces(7)
      assert Atelier.trace(trace.id) == nil
    end
  end

  describe "the middleware entry" do
    test "is empty with capture off, present with it on, and carries the process's job" do
      assert Atelier.observability_middleware(agent_id: "a", kind: "k") == []

      enable_observability([:capture])
      Atelier.Correlation.Ambient.put(oban_job_id: 42)
      on_exit(&Atelier.Correlation.Ambient.clear/0)

      # Which module records is the adapter's — see `Atelier.Sagents.CaptureEntryTest`.
      # What this package guarantees is that it asks, and that what it hands over
      # carries the process's ambient correlation.
      assert [{_module, opts}] = Atelier.observability_middleware(agent_id: "a", kind: "k")

      assert opts[:oban_job_id] == 42
      assert opts[:kind] == "k"
    end
  end
end

defmodule Atelier.Traces.TimelineTest do
  @moduledoc """
  The regression this file exists to prevent: a tool call rendered *before* the
  interaction that requested it. That's causally impossible, and it's what a
  naive `ORDER BY seq` produces, because LangChain fires
  `:on_tool_call_identified` before `:on_message_processed`.
  """

  use ExUnit.Case, async: true

  alias Atelier.Schema.TraceEvent
  alias Atelier.Traces.Timeline

  defp event(seq, type, payload) do
    %TraceEvent{
      id: "evt-#{seq}",
      trace_id: "trace-1",
      seq: seq,
      type: type,
      payload: payload,
      inserted_at: DateTime.add(~U[2026-08-06 12:00:00.000000Z], seq, :second)
    }
  end

  defp interaction(seq, call_ids, content \\ "thinking") do
    event(seq, "llm_interaction", %{
      "request" => %{"provider" => "grok", "model" => "grok-4.3"},
      "response" => %{
        "content" => content,
        "tool_calls" => Enum.map(call_ids, &%{"call_id" => &1, "name" => "tool_#{&1}"})
      }
    })
  end

  defp tool_call(seq, call_id, name \\ nil),
    do: event(seq, "tool_call", %{"call_id" => call_id, "name" => name || "tool_#{call_id}"})

  defp tool_result(seq, call_id, result \\ "ok"),
    do:
      event(seq, "tool_result", %{
        "call_id" => call_id,
        "name" => "tool_#{call_id}",
        "result" => result
      })

  describe "causal ordering" do
    test "a tool call emitted before its interaction still renders after it" do
      # Exactly the LangChain emission order: tool_call (seq 1) precedes the
      # llm_interaction (seq 2) that requested it.
      events = [
        event(0, "state_before", %{}),
        tool_call(1, "c1"),
        interaction(2, ["c1"]),
        tool_result(3, "c1")
      ]

      assert [{:event, %{type: "state_before"}}, {:turn, turn}] = Timeline.build(events)

      assert turn.interaction.seq == 2
      assert [group] = turn.tool_groups
      assert group.call.seq == 1
      assert group.result.seq == 3
    end

    test "the tool call appears nowhere else in the timeline" do
      events = [tool_call(1, "c1"), interaction(2, ["c1"]), tool_result(3, "c1")]

      entries = Timeline.build(events)

      # Consumed into its turn — not also rendered standalone.
      refute Enum.any?(entries, &match?({:event, %{type: "tool_call"}}, &1))
      refute Enum.any?(entries, &match?({:event, %{type: "tool_result"}}, &1))
    end

    test "turns render in interaction order across several rounds" do
      events = [
        tool_call(1, "c1"),
        interaction(2, ["c1"]),
        tool_result(3, "c1"),
        interaction(4, [], "final answer")
      ]

      assert [{:turn, first}, {:turn, second}] = Timeline.build(events)
      assert first.interaction.seq == 2
      assert second.interaction.seq == 4
      assert second.tool_groups == []
    end

    test "events arriving out of order are sorted before grouping" do
      shuffled = [interaction(2, ["c1"]), tool_result(3, "c1"), tool_call(1, "c1")]

      assert [{:turn, turn}] = Timeline.build(shuffled)
      assert [%{call: %{seq: 1}, result: %{seq: 3}}] = turn.tool_groups
    end
  end

  describe "pairing calls with results" do
    test "several tools in one turn each keep their own result" do
      events = [
        tool_call(1, "a"),
        tool_call(2, "b"),
        interaction(3, ["a", "b"]),
        tool_result(4, "b", "result-b"),
        tool_result(5, "a", "result-a")
      ]

      assert [{:turn, turn}] = Timeline.build(events)
      assert [group_a, group_b] = turn.tool_groups

      # Ordered the way the model asked, not the way results came back.
      assert group_a.call_id == "a"
      assert group_a.result.payload["result"] == "result-a"
      assert group_b.call_id == "b"
      assert group_b.result.payload["result"] == "result-b"
    end

    test "a tool error attaches like a result" do
      events = [
        tool_call(1, "c1"),
        interaction(2, ["c1"]),
        event(3, "tool_error", %{"call_id" => "c1", "name" => "tool_c1", "error" => "boom"})
      ]

      assert [{:turn, turn}] = Timeline.build(events)
      assert [%{error: %{payload: %{"error" => "boom"}}, result: nil}] = turn.tool_groups
    end

    test "a call with no result is pending, not dropped" do
      events = [tool_call(1, "c1"), interaction(2, ["c1"])]

      assert [{:turn, turn}] = Timeline.build(events)
      assert [group] = turn.tool_groups
      assert Timeline.pending?(group)
    end

    test "duration comes from the call/result timestamps" do
      events = [tool_call(1, "c1"), interaction(2, ["c1"]), tool_result(5, "c1")]

      assert [{:turn, turn}] = Timeline.build(events)
      assert [group] = turn.tool_groups
      assert Timeline.tool_duration_ms(group) == 4_000
    end
  end

  describe "degraded data" do
    test "a result with no matching interaction surfaces as an orphan" do
      # Happens when events were shed under load or capture started mid-turn.
      # Dropping it would hide that data is missing.
      events = [interaction(1, []), tool_result(2, "ghost")]

      assert [{:turn, _}, {:orphan_tools, [group]}] = Timeline.build(events)
      assert group.call_id == "ghost"
      assert group.call == nil
    end

    test "a tool call with no call_id falls back to matching by name" do
      events = [
        event(1, "tool_call", %{"name" => "search"}),
        event(2, "llm_interaction", %{
          "response" => %{"content" => "", "tool_calls" => [%{"name" => "search"}]}
        }),
        event(3, "tool_result", %{"name" => "search", "result" => "found"})
      ]

      assert [{:turn, turn}] = Timeline.build(events)
      assert [group] = turn.tool_groups
      assert group.inferred?
      assert group.name == "search"
    end

    test "a call_id reused across turns attaches to the turn that asked first" do
      events = [
        tool_call(1, "dup"),
        interaction(2, ["dup"]),
        tool_result(3, "dup"),
        interaction(4, ["dup"])
      ]

      assert [{:turn, first}, {:turn, second}] = Timeline.build(events)
      assert length(first.tool_groups) == 1
      assert second.tool_groups == []
    end

    test "an empty trace builds an empty timeline" do
      assert Timeline.build([]) == []
      assert Timeline.build(nil) == []
    end
  end

  describe "noise suppression" do
    test "llm_message is not rendered — the interaction already shows it" do
      events = [event(1, "llm_message", %{"message" => %{}}), interaction(2, [])]

      assert [{:turn, _}] = Timeline.build(events)
    end

    test "token usage attaches to the turn it followed" do
      events = [
        interaction(1, []),
        event(2, "token_usage", %{"input" => 100, "output" => 20}),
        interaction(3, []),
        event(4, "token_usage", %{"input" => 300, "output" => 40})
      ]

      assert [{:turn, first}, {:turn, second}] = Timeline.build(events)
      assert first.usage.payload["input"] == 100
      assert second.usage.payload["input"] == 300
    end

    test "state snapshots and errors stay in the timeline" do
      events = [
        event(0, "trace_started", %{}),
        event(1, "state_before", %{}),
        interaction(2, []),
        event(3, "error", %{"message" => "provider exploded"}),
        event(4, "state_after", %{})
      ]

      types =
        events
        |> Timeline.build()
        |> Enum.map(fn
          {:event, event} -> event.type
          {:turn, _} -> "turn"
          {:orphan_tools, _} -> "orphans"
        end)

      assert types == ["trace_started", "state_before", "turn", "error", "state_after"]
    end
  end

  test "tool_count/1 counts across turns and orphans" do
    events = [
      tool_call(1, "a"),
      interaction(2, ["a"]),
      tool_result(3, "a"),
      tool_result(4, "ghost")
    ]

    assert events |> Timeline.build() |> Timeline.tool_count() == 2
  end
end

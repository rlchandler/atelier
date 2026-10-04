defmodule Atelier.StreamTest do
  @moduledoc """
  Streams, where the database is: what a run and a composition put on the
  host's PubSub as they happen, and what a listener can rely on.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Stream
  alias Atelier.Stream.Event

  setup do
    world = Atelier.Test.StoreWorld.build()
    Atelier.Test.install_stub_runtime(content: "an answer in words")
    %{world: world}
  end

  defp events(stream, acc \\ []) do
    receive do
      {:atelier_stream, ^stream, %Event{} = event} ->
        if event.type in [:done, :error],
          do: Enum.reverse([event | acc]),
          else: events(stream, [event | acc])
    after
      2_000 -> Enum.reverse(acc)
    end
  end

  describe "an agent run" do
    test "streams started, the reply as deltas, the message, and done", %{world: w} do
      :ok = Stream.subscribe("conv-1")
      definition = Atelier.Runner.resolve(w.agent_key)
      {:ok, fixture} = Atelier.Store.get_fixture(w.fixture_id)

      {:ok, run} = Atelier.Runner.run(w.run_subject, definition, fixture, stream: "conv-1")

      events = events("conv-1")
      types = Enum.map(events, & &1.type)

      assert hd(types) == :started
      assert List.last(types) == :done
      assert List.last(events).data == %{"status" => "completed"}
      assert :message in types

      deltas = for %{type: :delta, data: %{"text" => text}} <- events, do: text
      assert Enum.join(deltas) == "an answer in words"

      # Numbered in order, and every event names the run it came from.
      assert Enum.map(events, & &1.seq) == Enum.to_list(0..(length(events) - 1))
      assert Enum.all?(events, &(&1.run_id == run.id))
    end

    test "no stream asked for, nothing broadcast", %{world: w} do
      :ok = Stream.subscribe("unasked")
      definition = Atelier.Runner.resolve(w.agent_key)
      {:ok, fixture} = Atelier.Store.get_fixture(w.fixture_id)

      {:ok, _run} = Atelier.Runner.run(w.run_subject, definition, fixture)
      refute_receive {:atelier_stream, _, _}, 100
    end

    test "a failed run closes its stream with error", %{world: w} do
      Atelier.Test.install_stub_runtime(result: {:error, "the provider said no"})
      :ok = Stream.subscribe("fails")
      definition = Atelier.Runner.resolve(w.agent_key)
      {:ok, fixture} = Atelier.Store.get_fixture(w.fixture_id)

      {:ok, _run} = Atelier.Runner.run(w.run_subject, definition, fixture, stream: "fails")

      assert %Event{type: :error, data: %{"message" => message}} = List.last(events("fails"))
      assert message =~ "the provider said no"
    end
  end

  describe "a composition" do
    test "one subscription follows every node, then done", %{world: w} do
      {:ok, version} = Atelier.Store.composition_version(w.composition_version_id)
      :ok = Stream.subscribe("build-1")

      {:ok, run} =
        Atelier.Runner.run_composition(version, %{"topic" => "otters"}, stream: "build-1")

      assert run.status == "completed"

      events = events("build-1")
      assert hd(events).type == :started
      assert %Event{type: :done, data: %{"status" => "completed"}} = List.last(events)

      node_events = for %{type: :node, node_id: id, data: %{"event" => e}} <- events, do: {id, e}

      for id <- ~w(start left right join) do
        assert {id, "started"} in node_events
        assert {id, "completed"} in node_events
      end

      # Each node's reply streams under its own node id.
      assert Enum.any?(events, &(&1.type == :delta and &1.node_id == "join"))
    end

    test "the stream is kept on the run, so a later drive streams to it too", %{world: w} do
      {:ok, version} = Atelier.Store.composition_version(w.composition_version_id)
      {:ok, run} = Atelier.Runner.start_composition(version, %{"topic" => "otters"}, stream: true)

      assert run.execution["stream"] == run.id
      :ok = Stream.subscribe(run.id)

      # Driven without being told the stream: it is the run's.
      {:ok, _done} = Atelier.Runner.drive_composition(run)
      assert %Event{type: :done} = List.last(events(run.id))
    end
  end

  describe "what may leave the agent" do
    test "tool arguments and results are redacted when the switch is on, and a result is capped" do
      previous = Application.get_env(:atelier, :stream_result_bytes)
      Application.put_env(:atelier, :stream_result_bytes, 10)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:atelier, :stream_result_bytes, previous),
          else: Application.delete_env(:atelier, :stream_result_bytes)
      end)

      call =
        Stream.prepare(:tool_call, %{"name" => "t", "arguments" => %{"api_key" => "sk-secret"}})

      refute inspect(call) =~ "sk-secret"

      result =
        Stream.prepare(:tool_result, %{"name" => "t", "result" => String.duplicate("é", 20)})

      assert result["truncated?"]
      assert byte_size(result["result"]) <= 10
      assert String.valid?(result["result"])

      short = Stream.prepare(:tool_result, %{"name" => "t", "result" => "ok"})
      assert short == %{"name" => "t", "result" => "ok", "truncated?" => false}
    end

    test "a stream name nobody could subscribe to is refused" do
      assert_raise ArgumentError, fn -> Stream.resolve("has spaces", nil) end
      assert_raise ArgumentError, fn -> Stream.resolve(true, nil) end
      assert Stream.resolve(true, "run-1") == "run-1"
      assert Stream.resolve(nil, "run-1") == nil
    end
  end
end

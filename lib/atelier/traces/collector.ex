defmodule Atelier.Traces.Collector do
  @moduledoc """
  The single writer for captured agent events.

  Agents `record/1` here and move on — they never await a write, so capture
  cannot add latency to a model turn. The Collector assigns the per-trace
  `seq`, batches inserts, upserts the trace rollups, and broadcasts for the
  live screens.

  ## Backpressure

  A cast is unbounded, so a traffic spike can grow this mailbox faster than
  the database drains it. Above the high-water mark (`:collector_high_water`)
  the Collector **drops events and counts the drops**, marking the affected
  traces, rather than growing without limit. Shedding load beats taking the
  application down with it — and a trace that lost events says so, because a
  silently incomplete trace is a trap.

  It also applies cluster-wide switch changes broadcast by
  `Atelier.Observability.set/2`.

  Internal. The public API is `Atelier`.
  """

  use GenServer

  alias Atelier.Config
  alias Atelier.Observability
  alias Atelier.Traces

  require Logger

  # Flush when either threshold trips, whichever comes first.
  @batch_size 50
  @flush_interval_ms 250

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Record one event. Fire-and-forget; never blocks the caller.

  `event` is `%{trace_id, type, payload}`, optionally `at`; `seq` is assigned
  here so ordering is global per trace rather than dependent on arrival.
  """
  @spec record(map()) :: :ok
  def record(event) do
    GenServer.cast(__MODULE__, {:record, event})
  catch
    # Capture must never break an agent, even if the Collector is restarting or
    # absent (a unit test without the supervision tree).
    :exit, _ -> :ok
  end

  @doc "Flush pending events synchronously. For tests and shutdown."
  @spec flush() :: :ok
  def flush, do: GenServer.call(__MODULE__, :flush, 15_000)

  @doc "Collector stats: pending, written, dropped, and the mailbox depth."
  @spec stats() :: map()
  def stats, do: GenServer.call(__MODULE__, :stats)

  @impl true
  def init(_opts) do
    case Application.get_env(:atelier, :pubsub) do
      nil -> :ok
      pubsub -> Phoenix.PubSub.subscribe(pubsub, Observability.settings_topic())
    end

    Process.flag(:trap_exit, true)
    {:ok, %{buffer: [], seqs: %{}, timer: nil, written: 0, dropped: 0, drops_by_trace: %{}}}
  end

  @impl true
  def handle_cast({:record, event}, state) do
    cond do
      overloaded?() -> {:noreply, drop(state, event)}
      duplicate_trace_started?(state, event) -> {:noreply, state}
      true -> {:noreply, state |> buffer(event) |> maybe_flush()}
    end
  end

  @impl true
  def handle_call(:flush, _from, state), do: {:reply, :ok, do_flush(state)}

  def handle_call(:stats, _from, state) do
    {:reply,
     %{
       pending: length(state.buffer),
       written: state.written,
       dropped: state.dropped,
       queue: message_queue_len()
     }, state}
  end

  @impl true
  def handle_info(:flush, state), do: {:noreply, do_flush(state)}

  # Our own node already applied this synchronously in `set/2`; re-applying it
  # on delivery would let an in-flight message undo a later reset.
  def handle_info({:atelier_observability, origin, _key, _value}, state) when origin == node(),
    do: {:noreply, state}

  def handle_info({:atelier_observability, _origin, key, value}, state) do
    Observability.put_local(key, value)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    # Best-effort final flush. On shutdown the repo may already be down, and
    # losing a partial batch of debug events is not worth a crash report on the
    # way out.
    do_flush(state)
    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  ## Internal -----------------------------------------------------------------

  defp buffer(state, event) do
    {seq, seqs} = next_seq(state.seqs, event.trace_id)

    entry = %{
      trace_id: event.trace_id,
      seq: seq,
      type: event.type,
      payload: event[:payload] || %{},
      inserted_at: event[:at] || DateTime.utc_now()
    }

    %{state | buffer: [entry | state.buffer], seqs: seqs} |> ensure_timer()
  end

  # A trace opens exactly once. The middleware's two entry points are disjoint
  # by construction, so this should not fire — it is here so the invariant
  # holds structurally rather than by reasoning about which hooks a given
  # execution path happens to call.
  defp duplicate_trace_started?(%{seqs: seqs}, %{type: "trace_started", trace_id: trace_id}),
    do: Map.has_key?(seqs, trace_id)

  defp duplicate_trace_started?(_state, _event), do: false

  defp next_seq(seqs, trace_id) do
    seq = Map.get(seqs, trace_id, 0)
    {seq, Map.put(seqs, trace_id, seq + 1)}
  end

  defp maybe_flush(%{buffer: buffer} = state) when length(buffer) >= @batch_size,
    do: do_flush(state)

  defp maybe_flush(state), do: state

  defp do_flush(%{buffer: []} = state), do: cancel_timer(state)

  defp do_flush(state) do
    events = Enum.reverse(state.buffer)

    case Traces.write_batch(events) do
      {:ok, written} ->
        broadcast(written)
        flush_drops(state)

        state
        |> cancel_timer()
        |> Map.merge(%{buffer: [], written: state.written + length(written), drops_by_trace: %{}})

      {:error, reason} ->
        # Losing observability data is strictly better than crashing the writer
        # and taking the next batch with it.
        Logger.error(
          "[atelier] trace batch write failed, dropping #{length(events)}: #{inspect(reason)}"
        )

        state
        |> cancel_timer()
        |> Map.merge(%{buffer: [], dropped: state.dropped + length(events)})
    end
  rescue
    # A repo that is unavailable — shutting down, or a test sandbox already
    # checked back in — must not take the Collector with it.
    error ->
      Logger.warning("[atelier] trace batch write raised: #{Exception.message(error)}")

      state
      |> cancel_timer()
      |> Map.merge(%{buffer: [], dropped: state.dropped + length(state.buffer)})
  end

  defp broadcast(events) do
    Enum.each(events, fn event ->
      Traces.broadcast(Traces.topic(event.trace_id), {:event, event})
    end)

    events
    |> Enum.map(& &1.trace_id)
    |> Enum.uniq()
    |> Enum.each(fn trace_id ->
      case Traces.get(trace_id) do
        nil -> :ok
        trace -> Traces.broadcast(Traces.index_topic(), {:trace, trace})
      end
    end)
  end

  # Drops are recorded against the trace so the screens can mark it incomplete.
  defp drop(state, event) do
    %{
      state
      | dropped: state.dropped + 1,
        drops_by_trace: Map.update(state.drops_by_trace, event.trace_id, 1, &(&1 + 1))
    }
  end

  defp flush_drops(%{drops_by_trace: drops}) when map_size(drops) == 0, do: :ok

  defp flush_drops(%{drops_by_trace: drops}) do
    Logger.warning("[atelier] shed #{Enum.sum(Map.values(drops))} trace events under load")
    Enum.each(drops, fn {trace_id, count} -> Traces.record_drops(trace_id, count) end)
  end

  defp overloaded?, do: message_queue_len() > Config.setting(:collector_high_water)

  defp message_queue_len do
    case Process.info(self(), :message_queue_len) do
      {:message_queue_len, len} -> len
      nil -> 0
    end
  end

  defp ensure_timer(%{timer: nil} = state),
    do: %{state | timer: Process.send_after(self(), :flush, @flush_interval_ms)}

  defp ensure_timer(state), do: state

  defp cancel_timer(%{timer: nil} = state), do: state

  defp cancel_timer(%{timer: timer} = state) do
    Process.cancel_timer(timer)
    %{state | timer: nil}
  end
end

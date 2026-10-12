defmodule Atelier.Traces do
  @moduledoc """
  Captured agent traces: reads for the screens, the write path the Collector
  uses, export, and retention.

  Capture itself happens in `Atelier.Runtime.Sagents.Observability` and is gated by
  `Atelier.Observability` — nothing here decides *whether* to record, only how
  records are stored and read.

  Progress is broadcast on `topic/1` for a trace's timeline and `index_topic/0`
  for the index, both wrapped `{:atelier_trace, event}`.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Config
  alias Atelier.Correlation
  alias Atelier.Schema.Trace
  alias Atelier.Schema.TraceEvent

  @index_topic "atelier:traces"

  @doc "The topic carrying one trace's events."
  @spec topic(String.t()) :: String.t()
  def topic(trace_id), do: "atelier:trace:#{trace_id}"

  @doc "The topic carrying trace rollups, for the index."
  @spec index_topic() :: String.t()
  def index_topic, do: @index_topic

  @doc "Subscribe the calling process to a trace's events."
  @spec subscribe(String.t()) :: :ok | {:error, term()}
  def subscribe(trace_id), do: Phoenix.PubSub.subscribe(Config.pubsub!(), topic(trace_id))

  @doc "Subscribe the calling process to trace rollups."
  @spec subscribe_index() :: :ok | {:error, term()}
  def subscribe_index, do: Phoenix.PubSub.subscribe(Config.pubsub!(), @index_topic)

  @doc false
  def broadcast(topic, event) do
    Phoenix.PubSub.broadcast(Config.pubsub!(), topic, {:atelier_trace, event})
  end

  ## Reads --------------------------------------------------------------------

  @doc """
  Traces newest first.

  Options: `:agent_key`, `:kind`, `:status`, `:since`, `:limit` (default 100),
  `:delegated` (`true` for only delegates, `false` to omit them), and
  `:filter` — a keyword over declared correlation fields, so
  `filter: [conversation_id: id]` is "everything that happened in this
  conversation" whatever agent did it.
  """
  @spec list(keyword()) :: [Trace.t()]
  def list(opts \\ []) do
    Trace
    |> maybe_where(:agent_key, opts[:agent_key])
    |> maybe_where(:kind, opts[:kind])
    |> maybe_where(:status, opts[:status])
    |> correlation_filters(opts[:filter] || [])
    |> since(opts[:since])
    |> order_by([t], desc: t.inserted_at)
    |> limit(^(opts[:limit] || 100))
    |> repo().all()
  end

  defp maybe_where(query, _field, nil), do: query
  defp maybe_where(query, _field, ""), do: query
  defp maybe_where(query, field, value), do: where(query, [t], field(t, ^field) == ^value)

  # Only declared fields, cast to the declared type — a filter value arrives
  # from a URL as a string, and a bigint column compared to "42" is a query
  # that never matches.
  defp correlation_filters(query, filters) do
    Enum.reduce(filters, query, fn {field, value}, acc ->
      case {Correlation.fetch(field), value} do
        {nil, _} ->
          acc

        {_, nil} ->
          acc

        {_, ""} ->
          acc

        {declared, value} ->
          where(acc, [t], field(t, ^field) == ^cast(value, declared.field_type))
      end
    end)
  end

  defp cast(value, :integer) when is_binary(value), do: String.to_integer(value)
  defp cast(value, _type), do: value

  defp since(query, nil), do: query
  defp since(query, %DateTime{} = at), do: where(query, [t], t.inserted_at >= ^at)

  @doc "The distinct kinds present, for a filter."
  @spec kinds(keyword()) :: [String.t()]
  def kinds(opts \\ []) do
    Trace
    |> maybe_where(:agent_key, opts[:agent_key])
    |> select([t], t.kind)
    |> distinct(true)
    |> order_by([t], t.kind)
    |> repo().all()
  end

  @doc "A composition run's node traces, in the order they started."
  @spec for_composition_run(String.t()) :: [Trace.t()]
  def for_composition_run(composition_run_id) when is_binary(composition_run_id) do
    Trace
    |> where([t], t.composition_run_id == ^composition_run_id)
    |> order_by([t], asc: t.started_at, asc: t.inserted_at)
    |> repo().all()
  end

  @doc "Every agent key a trace has been recorded under, sorted."
  @spec agent_keys() :: [String.t()]
  def agent_keys do
    Trace
    |> where([t], not is_nil(t.agent_key))
    |> select([t], t.agent_key)
    |> distinct(true)
    |> order_by([t], t.agent_key)
    |> repo().all()
  end

  @doc "One trace, or nil."
  @spec get(String.t()) :: Trace.t() | nil
  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, _} -> repo().get(Trace, id)
      :error -> nil
    end
  end

  @doc "A trace's events in `seq` order."
  @spec events(String.t()) :: [TraceEvent.t()]
  def events(trace_id) do
    TraceEvent
    |> where([e], e.trace_id == ^trace_id)
    |> order_by([e], asc: e.seq)
    |> repo().all()
  end

  @doc "One event, or nil. The seed for a fixture."
  @spec get_event(String.t()) :: TraceEvent.t() | nil
  def get_event(id) do
    case Ecto.UUID.cast(id) do
      {:ok, _} -> repo().get(TraceEvent, id)
      :error -> nil
    end
  end

  @doc "Just the `llm_interaction` events, in order."
  @spec interactions(String.t()) :: [TraceEvent.t()]
  def interactions(trace_id) do
    TraceEvent
    |> where([e], e.trace_id == ^trace_id and e.type == "llm_interaction")
    |> order_by([e], asc: e.seq)
    |> repo().all()
  end

  @doc """
  The traces delegated to by `trace_id`, oldest first.

  A sub-agent runs in an isolated process and the parent sees only the final
  result, so without this the interesting half of a delegation — every turn
  the delegate took, every tool it called — is in the database and invisible.
  """
  @spec child_traces(String.t()) :: [Trace.t()]
  def child_traces(trace_id) when is_binary(trace_id) do
    repo().all(
      from(t in Trace,
        where: t.parent_trace_id == ^trace_id,
        order_by: [asc: t.started_at, asc: t.inserted_at]
      )
    )
  end

  @doc """
  Token usage for a trace and, separately, for everything it delegated to.

  Reported apart rather than summed into one number: a parent that looks
  cheap because its children were expensive is a reporting bug.
  """
  @spec usage_with_delegates(Trace.t()) :: %{own: map(), delegated: map(), total: map()}
  def usage_with_delegates(%Trace{} = trace) do
    own = trace.token_usage || %{}

    delegated =
      trace.id
      |> child_traces()
      |> Enum.reduce(%{}, fn child, acc -> merge_usage(acc, child.token_usage || %{}) end)

    %{own: own, delegated: delegated, total: merge_usage(own, delegated)}
  end

  defp merge_usage(a, b) do
    Map.merge(a, b, fn _key, left, right ->
      if is_number(left) and is_number(right), do: left + right, else: right
    end)
  end

  ## Writes -------------------------------------------------------------------

  @doc """
  Insert a batch of events and roll their effects up onto the parent traces.

  One transaction, so a trace's rollup can never disagree with the events
  actually stored. Events whose trace row does not exist yet are fine — the
  upsert creates it from the batch's `trace_started` attrs, or a stub.
  """
  @spec write_batch([map()]) :: {:ok, [TraceEvent.t()]} | {:error, term()}
  def write_batch([]), do: {:ok, []}

  def write_batch(events) do
    repo().transaction(fn ->
      # Idempotent on `(trace_id, seq)`: an event already stored is skipped, and
      # not counted into the rollups a second time. A runner across a network
      # retries a batch whose response it lost, and the retry must not double a
      # trace's event count or collide with its own first attempt.
      fresh = unstored(events)

      fresh
      |> Enum.group_by(& &1.trace_id)
      |> Enum.each(fn {trace_id, trace_events} -> upsert_trace!(trace_id, trace_events) end)

      inserted = Enum.map(fresh, &insert_event!/1)

      fresh
      |> Enum.filter(&(&1.type == "token_usage"))
      |> Enum.map(& &1.trace_id)
      |> Enum.uniq()
      |> Enum.each(&total_usage!/1)

      inserted
    end)
  end

  # A trace's usage is the sum of every `token_usage` event it has stored,
  # read back after this batch's are in. Each batch's own sum, set on the
  # trace, kept only the last batch's calls: a trace whose model calls
  # arrived over several batches reported a fraction of what it used.
  defp total_usage!(trace_id) do
    usage =
      TraceEvent
      |> where([e], e.trace_id == ^trace_id and e.type == "token_usage")
      |> select([e], e.payload)
      |> repo().all()
      |> Enum.reduce(%{}, &merge_usage(&2, &1 || %{}))

    Trace
    |> where([t], t.id == ^trace_id)
    |> repo().update_all(set: [token_usage: usage])
  end

  defp unstored(events) do
    trace_ids = events |> Enum.map(& &1.trace_id) |> Enum.uniq() |> Enum.filter(&uuid?/1)

    stored =
      if trace_ids == [] do
        MapSet.new()
      else
        TraceEvent
        |> where([e], e.trace_id in ^trace_ids)
        |> select([e], {e.trace_id, e.seq})
        |> repo().all()
        |> MapSet.new()
      end

    events
    |> Enum.uniq_by(&{&1.trace_id, &1.seq})
    |> Enum.reject(&MapSet.member?(stored, {&1.trace_id, &1.seq}))
  end

  defp uuid?(id), do: is_binary(id) and match?({:ok, _}, Ecto.UUID.cast(id))

  @doc """
  The next free `seq` for a trace, read from what is already stored.

  The Collector keeps the counter in memory, so this is what it asks after a
  restart or a cache eviction. Without it a restarted Collector starts a live
  trace back at `0`, collides with the stored row on
  `unique_index(:atelier_events, [:trace_id, :seq])`, and takes the whole batch
  down with it.
  """
  @spec next_seq(String.t()) :: non_neg_integer()
  def next_seq(trace_id) do
    TraceEvent
    |> where([e], e.trace_id == ^trace_id)
    |> select([e], max(e.seq))
    |> repo().one()
    |> case do
      nil -> 0
      max -> max + 1
    end
  end

  @doc "Record that the Collector shed `count` events for a trace under load."
  @spec record_drops(String.t(), pos_integer()) :: :ok
  def record_drops(trace_id, count) do
    {_, _} =
      Trace
      |> where([t], t.id == ^trace_id)
      |> repo().update_all(inc: [dropped_count: count])

    :ok
  end

  @doc "Insert a trace row directly. For tests and imports; capture goes through the Collector."
  @spec insert_trace(map()) :: {:ok, Trace.t()} | {:error, Ecto.Changeset.t()}
  def insert_trace(attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {k, v} end)
    attrs = Map.put_new(attrs, :id, Ecto.UUID.generate())

    %Trace{}
    |> Trace.changeset(attrs)
    |> repo().insert()
  end

  @doc "Insert one event directly. For tests and imports."
  @spec insert_event(map()) :: {:ok, TraceEvent.t()} | {:error, Ecto.Changeset.t()}
  def insert_event(attrs) do
    %TraceEvent{}
    |> TraceEvent.changeset(attrs)
    |> repo().insert()
  end

  ## Export -------------------------------------------------------------------

  @doc "A trace and all its events as a JSON-safe map."
  @spec export(String.t()) :: {:ok, map()} | {:error, :not_found}
  def export(trace_id) do
    case get(trace_id) do
      nil ->
        {:error, :not_found}

      trace ->
        {:ok,
         %{
           format: 2,
           exported_at: DateTime.utc_now(),
           trace: trace_json(trace),
           events: Enum.map(events(trace_id), &event_json/1)
         }}
    end
  end

  @doc false
  def trace_json(%Trace{} = trace) do
    trace
    |> Map.from_struct()
    |> Map.drop([:__meta__, :events, :updated_at])
  end

  @doc false
  def event_json(%TraceEvent{} = event) do
    Map.take(event, [:id, :trace_id, :seq, :type, :payload, :inserted_at])
  end

  ## Retention ----------------------------------------------------------------

  @doc """
  Delete traces (and, by cascade, their events) older than `days`.

  Required rather than optional: `llm_interaction` stores full requests
  untruncated, so this is the biggest table the library writes. When it runs
  is the host's business; the library ships no scheduler.
  """
  @spec prune(pos_integer()) :: {non_neg_integer(), nil}
  def prune(days) do
    cutoff = DateTime.add(DateTime.utc_now(), -days * 24 * 60 * 60, :second)

    # Files a runner uploaded belong to the traces they were written in, and
    # outliving them would keep exactly the bytes nobody can navigate to.
    Atelier.Blobs.prune(days)

    result =
      Trace
      |> where([t], t.inserted_at < ^cutoff)
      |> repo().delete_all()

    # SQLite does not return freed pages to the filesystem on its own.
    Atelier.Dialect.current().after_prune(repo())
    result
  end

  ## Internal -----------------------------------------------------------------

  defp insert_event!(event) do
    %TraceEvent{}
    |> TraceEvent.changeset(event)
    |> repo().insert!()
  end

  # One statement per trace per batch: create the row if this is its first
  # event, otherwise increment the rollups. `on_conflict: :replace` would lose
  # counts from a concurrent batch, so the counters are incremented rather than
  # set.
  defp upsert_trace!(trace_id, events) do
    # What a later batch would set on conflict applies to the first batch too:
    # a short run whose whole timeline lands at once still records its model,
    # its usage, and that it finished.
    base = Map.merge(trace_attrs(trace_id, events), Map.new(conflict_updates(events)))

    {inserted, _} =
      repo().insert_all(
        Trace,
        [base],
        on_conflict: [
          inc: [
            event_count: base.event_count,
            tool_call_count: base.tool_call_count,
            interaction_count: base.interaction_count
          ],
          set: conflict_updates(events)
        ],
        conflict_target: :id
      )

    inserted
  end

  defp trace_attrs(trace_id, events) do
    now = DateTime.utc_now()
    started = Enum.find(events, &(&1.type == "trace_started"))
    meta = (started && started.payload["trace"]) || %{}

    correlation =
      Map.new(Correlation.fields(), fn field ->
        {field.name, cast_correlation(meta[to_string(field.name)], field.field_type)}
      end)

    Map.merge(correlation, %{
      id: trace_id,
      agent_id: meta["agent_id"] || "unknown",
      agent_key: meta["agent_key"],
      agent_version_id: cast_id(meta["agent_version_id"]),
      kind: meta["kind"] || "unknown",
      parent_trace_id: cast_id(meta["parent_trace_id"]),
      delegation_call_id: meta["delegation_call_id"],
      delegated: meta["delegated"] == true,
      composition_run_id: cast_id(meta["composition_run_id"]),
      node_run_id: cast_id(meta["node_run_id"]),
      iteration: meta["iteration"],
      node_label: meta["node_label"],
      # An interaction is the best source of the model; a call that failed
      # before any response produced none, so an error event carrying the model
      # it was calling is the fallback that keeps a failed trace able to name a
      # provider.
      model:
        meta["model"] ||
          latest(events, ["llm_interaction"], &get_in(&1.payload, ["request", "model"])) ||
          latest(events, ["error"], &get_in(&1.payload, ["model"])),
      provider:
        meta["provider"] ||
          latest(events, ["llm_interaction"], &get_in(&1.payload, ["request", "provider"])) ||
          latest(events, ["error"], &get_in(&1.payload, ["provider"])),
      status: "running",
      started_at: now,
      event_count: length(events),
      tool_call_count: Enum.count(events, &(&1.type == "tool_call")),
      interaction_count: Enum.count(events, &(&1.type == "llm_interaction")),
      dropped_count: 0,
      token_usage: %{},
      inserted_at: now,
      updated_at: now
    })
  end

  # Only fields a later batch can legitimately learn: the model actually used,
  # the final state and terminal status. Usage is summed over every stored
  # event once the batch is in (`total_usage!/1`), not set from one batch.
  defp conflict_updates(events) do
    [updated_at: DateTime.utc_now()]
    |> maybe_put(
      :model,
      latest(events, ["llm_interaction"], &get_in(&1.payload, ["request", "model"]))
    )
    |> maybe_put(
      :provider,
      latest(events, ["llm_interaction"], &get_in(&1.payload, ["request", "provider"]))
    )
    |> maybe_put(:final_state, latest(events, ["state_after"], & &1.payload))
    |> maybe_put(:error, latest(events, ["error"], &inspect_error/1))
    |> maybe_put(:status, terminal_status(events))
    |> maybe_put(:ended_at, terminal_status(events) && DateTime.utc_now())
  end

  defp terminal_status(events) do
    cond do
      Enum.any?(events, &(&1.type == "error")) -> "error"
      Enum.any?(events, &(&1.type == "state_after" and &1.payload["final?"])) -> "completed"
      true -> nil
    end
  end

  defp latest(events, types, fun) do
    events
    |> Enum.filter(&(&1.type in types))
    |> List.last()
    |> case do
      nil -> nil
      event -> fun.(event)
    end
  end

  defp inspect_error(%{payload: payload}), do: payload["message"] || inspect(payload)

  defp maybe_put(keyword, _key, nil), do: keyword
  defp maybe_put(keyword, key, value), do: Keyword.put(keyword, key, value)

  defp cast_id(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp cast_id(_), do: nil

  # Round-trips through jsonb, so an integer comes back an integer — but a
  # string is accepted too rather than silently dropping the only link.
  defp cast_correlation(nil, _type), do: nil
  defp cast_correlation(value, :binary_id), do: cast_id(value)
  defp cast_correlation(value, :integer) when is_integer(value), do: value

  defp cast_correlation(value, :integer) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp cast_correlation(value, _type), do: value

  defp repo, do: Config.repo!()
end

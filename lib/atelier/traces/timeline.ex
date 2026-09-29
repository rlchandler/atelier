defmodule Atelier.Traces.Timeline do
  @moduledoc """
  Regroups a trace's flat event list into **turns**, so the UI can show what
  actually happened rather than the order the callbacks fired.

  ## Why this exists

  `seq` records emission order, faithfully — and emission order is causally
  backwards for tool calls. A framework generally notices the tool calls in a
  response while parsing it, and emits one event per call *before* it emits the
  interaction that contains them. The Sagents adapter does exactly that
  (`LangChain.Chains.LLMChain` fires `:on_tool_call_identified` ahead of
  `:on_message_processed`), and any adapter that streams is likely to, because
  the calls are known before the turn is finished.

  So this module must not assume `seq` order is causal order. It reads the
  interaction as the parent and claims the tool-call events that precede it,
  which is true whichever adapter produced them.

  So a naive `ORDER BY seq` renders a tool call before the model turn that
  requested it, which is impossible. Sorting by timestamp doesn't help either —
  these fire microseconds apart in the same reduction.

  The fix is to reconstruct causal order from **structure**: an interaction's
  `response.tool_calls[].call_id` is the authoritative list of what that turn
  asked for, so every `tool_call` / `tool_result` / `tool_error` can be attached
  to its owning interaction regardless of `seq`.

  `seq` keeps meaning "when we saw it"; this module answers "what happened".
  Two different questions — the middleware is not the place to fix it, because
  buffering events to reorder them risks losing them on a crash.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Schema.TraceEvent

  @tool_types ~w(tool_call tool_result tool_error)

  @typedoc "A tool call paired with whatever came back from it."
  @type tool_group :: %{
          call: TraceEvent.t() | nil,
          result: TraceEvent.t() | nil,
          error: TraceEvent.t() | nil,
          call_id: String.t() | nil,
          name: String.t() | nil,
          inferred?: boolean()
        }

  @typedoc """
  One model turn: the interaction, the tools it invoked, and its token usage.
  """
  @type turn :: %{
          interaction: TraceEvent.t(),
          tool_groups: [tool_group()],
          usage: TraceEvent.t() | nil
        }

  @typedoc """
  An ordered timeline entry.

    * `{:turn, turn}` — a model turn with its tools nested underneath
    * `{:event, event}` — anything standalone (state snapshots, errors, …)
    * `{:orphan_tools, [tool_group]}` — tool activity that belongs to no captured
      interaction; shown rather than dropped, because it means data is missing
  """
  @type entry :: {:turn, turn()} | {:event, TraceEvent.t()} | {:orphan_tools, [tool_group()]}

  @doc """
  Build the ordered timeline for a trace's events.

  Events may arrive in any order; they are sorted by `seq` first.
  """
  @spec build([TraceEvent.t()]) :: [entry()]
  def build(events) when is_list(events) do
    events = Enum.sort_by(events, & &1.seq)

    interactions = Enum.filter(events, &(&1.type == "llm_interaction"))
    tool_events = Enum.filter(events, &(&1.type in @tool_types))

    # call_id => interaction id. First claim wins, so a call_id reused across
    # turns attaches to the earliest turn that asked for it rather than being
    # yanked to the last one.
    owners =
      for interaction <- interactions,
          call_id <- requested_call_ids(interaction),
          reduce: %{} do
        acc -> Map.put_new(acc, call_id, interaction.id)
      end

    {claimed, orphans} = partition_tool_events(tool_events, owners, interactions)

    consumed = consumed_ids(claimed, orphans, events)

    events
    |> Enum.flat_map(&entry_for(&1, claimed, consumed, events))
    |> append_orphans(orphans)
  end

  def build(_), do: []

  @doc "Total tool calls across a built timeline — for headers and counts."
  @spec tool_count([entry()]) :: non_neg_integer()
  def tool_count(entries) do
    Enum.reduce(entries, 0, fn
      {:turn, turn}, acc -> acc + length(turn.tool_groups)
      {:orphan_tools, groups}, acc -> acc + length(groups)
      _, acc -> acc
    end)
  end

  @doc """
  How long a tool took, in milliseconds, or nil when either end is missing.
  """
  @spec tool_duration_ms(tool_group()) :: integer() | nil
  def tool_duration_ms(%{call: %{inserted_at: %DateTime{} = start}} = group) do
    case group.result || group.error do
      %{inserted_at: %DateTime{} = stop} -> DateTime.diff(stop, start, :millisecond)
      _ -> nil
    end
  end

  def tool_duration_ms(_), do: nil

  @doc "True when a call was made but nothing ever came back."
  @spec pending?(tool_group()) :: boolean()
  def pending?(%{call: call, result: nil, error: nil}) when not is_nil(call), do: true
  def pending?(_), do: false

  # ---------------------------------------------------------------------------
  # Internal
  # ---------------------------------------------------------------------------

  defp entry_for(%{type: "llm_interaction"} = event, claimed, _consumed, events) do
    [
      {:turn,
       %{
         interaction: event,
         tool_groups: Map.get(claimed, event.id, []),
         usage: usage_for(event, events)
       }}
    ]
  end

  # Tool events render inside their turn; the redundant llm_message never renders
  # (the interaction already shows the same content, in a more useful form).
  defp entry_for(%{type: "llm_message"}, _claimed, _consumed, _events), do: []

  defp entry_for(%{type: "token_usage"} = event, _claimed, consumed, _events) do
    if MapSet.member?(consumed, event.id), do: [], else: [{:event, event}]
  end

  defp entry_for(%{type: type} = event, _claimed, consumed, _events) when type in @tool_types do
    if MapSet.member?(consumed, event.id), do: [], else: [{:event, event}]
  end

  defp entry_for(event, _claimed, _consumed, _events), do: [{:event, event}]

  # Attach the usage event that follows an interaction. Usage is reported once
  # the provider has answered, so the next `token_usage` by seq belongs to the
  # turn that just closed. `Atelier.Traces.Payload` requires that ordering of
  # every adapter for this reason.
  defp usage_for(interaction, events) do
    events
    |> Enum.filter(&(&1.type == "token_usage" and &1.seq > interaction.seq))
    |> Enum.find(fn usage ->
      not Enum.any?(
        events,
        &(&1.type == "llm_interaction" and &1.seq > interaction.seq and &1.seq < usage.seq)
      )
    end)
  end

  defp partition_tool_events(tool_events, owners, interactions) do
    {identified, anonymous} = Enum.split_with(tool_events, &has_call_id?/1)

    groups = groups_by_call_id(identified) ++ groups_by_name(anonymous)

    {claimed, orphaned} =
      Enum.reduce(groups, {%{}, []}, fn group, {claimed, orphaned} ->
        case owner_for(group, owners, interactions) do
          nil -> {claimed, [group | orphaned]}
          owner_id -> {Map.update(claimed, owner_id, [group], &(&1 ++ [group])), orphaned}
        end
      end)

    {order_within_turns(claimed, interactions), Enum.sort_by(orphaned, &group_seq/1)}
  end

  defp has_call_id?(event) do
    case event.payload["call_id"] do
      id when is_binary(id) and id != "" -> true
      _ -> false
    end
  end

  defp groups_by_call_id(events) do
    events
    |> Enum.group_by(& &1.payload["call_id"])
    |> Enum.map(fn {call_id, group_events} -> to_group(group_events, call_id, false) end)
  end

  # Some providers omit call_id entirely. Pair by tool name and ordinal: the Nth
  # call of a name goes with the Nth result of that name. Keyed on the event's own
  # seq instead, a call and its result would never land in the same group.
  defp groups_by_name(events) do
    events
    |> Enum.group_by(& &1.payload["name"])
    |> Enum.flat_map(fn {_name, group_events} ->
      calls = Enum.filter(group_events, &(&1.type == "tool_call"))
      outcomes = Enum.filter(group_events, &(&1.type in ~w(tool_result tool_error)))

      pair_by_ordinal(calls, outcomes)
    end)
  end

  defp pair_by_ordinal(calls, outcomes) do
    count = max(length(calls), length(outcomes))

    for index <- 0..max(count - 1, 0), count > 0 do
      [Enum.at(calls, index), Enum.at(outcomes, index)]
      |> Enum.reject(&is_nil/1)
      |> to_group(nil, true)
    end
  end

  defp to_group(events, call_id, inferred?) do
    %{
      call: Enum.find(events, &(&1.type == "tool_call")),
      result: Enum.find(events, &(&1.type == "tool_result")),
      error: Enum.find(events, &(&1.type == "tool_error")),
      call_id: call_id,
      name: events |> List.first() |> then(& &1.payload["name"]),
      inferred?: inferred?
    }
  end

  defp owner_for(%{call_id: call_id}, owners, _interactions) when is_binary(call_id),
    do: Map.get(owners, call_id)

  # Without a call_id, fall back to the nearest interaction that requested a tool
  # of this name. `inferred?` is already set so the UI can say the pairing is a
  # guess rather than the model's own bookkeeping.
  defp owner_for(%{name: name} = group, _owners, interactions) do
    seq = group_seq(group)
    candidates = Enum.filter(interactions, &(name in requested_names(&1)))

    # Not "the interaction before this call" — tool calls are emitted *before*
    # the interaction that requested them, which is this module's whole premise.
    # Prefer the first interaction at or after the call, falling back to the
    # nearest earlier one.
    (Enum.find(candidates, &(&1.seq >= seq)) || List.last(candidates))
    |> case do
      nil -> nil
      interaction -> interaction.id
    end
  end

  # Within a turn, order tools the way the model asked for them, not the way the
  # callbacks fired.
  defp order_within_turns(claimed, interactions) do
    index = Map.new(interactions, &{&1.id, requested_call_ids(&1)})

    Map.new(claimed, fn {interaction_id, groups} ->
      requested = Map.get(index, interaction_id, [])

      {interaction_id,
       Enum.sort_by(groups, fn group ->
         case Enum.find_index(requested, &(&1 == group.call_id)) do
           nil -> {1, group_seq(group)}
           position -> {0, position}
         end
       end)}
    end)
  end

  defp consumed_ids(claimed, orphans, events) do
    from_groups =
      (Map.values(claimed) |> List.flatten()) ++ orphans

    tool_ids =
      from_groups
      |> Enum.flat_map(fn group -> [group.call, group.result, group.error] end)
      |> Enum.reject(&is_nil/1)
      |> Enum.map(& &1.id)

    usage_ids =
      events
      |> Enum.filter(&(&1.type == "llm_interaction"))
      |> Enum.map(&usage_for(&1, events))
      |> Enum.reject(&is_nil/1)
      |> Enum.map(& &1.id)

    MapSet.new(tool_ids ++ usage_ids)
  end

  defp append_orphans(entries, []), do: entries
  defp append_orphans(entries, orphans), do: entries ++ [{:orphan_tools, orphans}]

  defp requested_call_ids(interaction) do
    interaction
    |> requested_tool_calls()
    |> Enum.map(& &1["call_id"])
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  defp requested_names(interaction) do
    interaction |> requested_tool_calls() |> Enum.map(& &1["name"])
  end

  defp requested_tool_calls(%{payload: %{"response" => %{"tool_calls" => calls}}})
       when is_list(calls),
       do: calls

  defp requested_tool_calls(_), do: []

  defp group_seq(group) do
    [group.call, group.result, group.error]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(& &1.seq)
    |> Enum.min(fn -> 0 end)
  end
end

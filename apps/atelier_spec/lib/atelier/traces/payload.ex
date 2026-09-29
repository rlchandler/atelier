defmodule Atelier.Traces.Payload do
  @moduledoc """
  The shape of a captured trace event, as every adapter must produce it.

  A trace is this library's record of what an agent actually did, and it is
  read by the timeline, the payload formatter, the fixture-from-trace path and
  the replay runtime. All four of those are framework-neutral, so the events
  they read have to be too.

  This module is the written-down format. It exists because the alternative —
  "whatever the first adapter happened to emit" — is not a contract, and a
  second adapter cannot be written against it. An adapter converts its own
  framework's structs into these shapes; nothing downstream of capture should
  know what framework produced them.

  ## The event types

  Ten types, ordered by the Collector-assigned `seq` within a trace:

  | Type | Emitted when | Payload |
  |---|---|---|
  | `trace_started` | the agent is constructed | `%{"trace" => meta, "state" => state}` |
  | `state_before` | before a turn | a state snapshot |
  | `state_after` | after a turn | a state snapshot, with `"final?"` |
  | `llm_message` | the model returned a message | `%{"message" => message}` |
  | `llm_interaction` | a full request/response pair | `%{"request" => request, "response" => message}` |
  | `tool_call` | the model asked for a tool | `%{"name" =>, "call_id" =>, "arguments" =>}` |
  | `tool_result` | a tool answered | `%{"name" =>, "call_id" =>, "result" =>}` |
  | `tool_error` | a tool failed | `%{"name" =>, "call_id" =>, "error" =>}` |
  | `token_usage` | the provider reported usage | a usage map |
  | `error` | the run failed | `%{"source" =>, "message" =>}` |

  `llm_interaction` is the replay-grade one: everything needed to reconstruct
  the request, paired with what came back. `Atelier.Runs` replay and
  `fixture_from_interaction` both read it, so an adapter that cannot produce it
  gives up replay.

  ## The value shapes

  A **message** is `%{"role" =>, "content" =>, "tool_calls" =>, "tool_call_id"
  =>, "name" =>, "status" =>}`, where `role` is one of `user`, `assistant`,
  `system`, `tool`, and `content` is a string or a list of **content parts**.

  A **content part** is `%{"type" =>, "content" =>}`. `type` is `"text"` for
  anything a person should read; any other type is carried but not shown.
  `Atelier.Transcript.text_of/1` is the reader, and it is the reason a part
  that is not text must still be a map with a `"type"` rather than a bare
  framework struct.

  A **tool call** is `%{"call_id" =>, "name" =>, "arguments" =>}`. `arguments`
  is a map where the adapter has one, and the string it arrived as where it does
  not — a streaming call carries partial JSON, and storing that is the honest
  record of what the model had said so far. A reader that needs a map decodes it
  and tolerates failing to.

  A **request** is `%{"system" =>, "messages" =>, "tools" =>, "provider" =>,
  "model" =>, "params" =>}`. `params` is what a replay has to send again —
  `temperature`, `max_tokens`, `json_schema`, `stream` — and an adapter for a
  provider that *requires* one of those has to record it or give up replay.

  A **usage** map uses `"input"`, `"output"` and `"total"`.

  Everything is JSON-encodable, because it is stored as `jsonb` and read back
  by a process that may be running different code than the one that wrote it.

  ## What an adapter is not required to produce

  A state snapshot needs `"messages"` and nothing else. `"todos"` and
  `"metadata"` appear in the ones the shipped adapters write because their
  framework has those ideas; nothing downstream reads them out of a trace, and an
  adapter whose framework has no equivalent leaves them out.

  `docs/trace-format-review.md` is a reading of this format against a
  provider-direct adapter — one with no agent framework at all — and is where the
  format's neutrality is argued rather than assumed.

  Internal. The public API is `Atelier`.
  """

  @types ~w(trace_started state_before state_after llm_message llm_interaction
            tool_call tool_result tool_error token_usage error)

  @roles ~w(user assistant system tool)

  @doc "The event types a trace can carry."
  @spec types() :: [String.t()]
  def types, do: @types

  @doc "The roles a message can have."
  @spec roles() :: [String.t()]
  def roles, do: @roles

  @doc """
  Whether `payload` is shaped the way `type` requires.

  Deliberately shallow: it checks the keys an event is useless without, not
  every key it may carry. An adapter that passes this is producing something
  the timeline can render; an adapter that fails it has a bug worth catching in
  its own test suite rather than in production data.
  """
  @spec valid?(String.t(), term()) :: boolean()
  def valid?(type, payload)

  def valid?("trace_started", %{"trace" => trace}) when is_map(trace), do: true
  def valid?("state_before", %{} = payload), do: Map.has_key?(payload, "messages")
  def valid?("state_after", %{} = payload), do: Map.has_key?(payload, "messages")
  def valid?("llm_message", %{"message" => message}), do: message?(message)

  def valid?("llm_interaction", %{"request" => request, "response" => response}),
    do: is_map(request) and is_map(response)

  def valid?("tool_call", %{"name" => name}) when is_binary(name), do: true
  def valid?("tool_result", %{"name" => name}) when is_binary(name), do: true
  def valid?("tool_error", %{"name" => name}) when is_binary(name), do: true
  def valid?("token_usage", %{} = _usage), do: true
  def valid?("error", %{"message" => message}) when is_binary(message), do: true
  def valid?(_type, _payload), do: false

  @doc "Whether `term` is a message this library can read."
  @spec message?(term()) :: boolean()
  def message?(%{"role" => role} = message) when role in @roles,
    do: content?(Map.get(message, "content"))

  def message?(_), do: false

  defp content?(nil), do: true
  defp content?(content) when is_binary(content), do: true
  defp content?(parts) when is_list(parts), do: Enum.all?(parts, &part?/1)
  defp content?(_), do: false

  defp part?(%{"type" => type}) when is_binary(type), do: true
  defp part?(part) when is_binary(part), do: true
  defp part?(_), do: false
end

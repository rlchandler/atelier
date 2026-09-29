# Is the trace format framework-neutral?

Two adapters now write traces, and the parity test in `atelier_sagents` proves
they write comparable ones. That proof is weaker than it looks: `atelier_sagents` and
`atelier_langchain` both carry LangChain messages, so a shape that only LangChain
produces would pass and nobody would learn anything.

This is the check that covers the gap. It is a reading rather than a test,
because writing a third adapter to find out is the expensive way to ask a
question you can answer by reading. The subject is a **provider-direct**
adapter — one calling Anthropic's Messages API and OpenAI's Chat Completions
over HTTP, with no agent framework and no LangChain at all.

The question is narrow: **could such an adapter produce every event
`Atelier.Traces.Payload` describes, and would everything downstream still read?**

## Who reads a trace

Five readers, and the format is only as neutral as the least neutral of them:

| Reader | Reads |
|---|---|
| `Atelier.Traces.Timeline` | every event type, in `seq` order |
| `Atelier.Transcript` | a message's content, however stored |
| `Atelier.Fixtures.from_trace/3` | an `llm_interaction`'s `request` |
| `Atelier.Runs.record_captured/4` | the same, plus `response` and `token_usage` |
| `Atelier.Runs.captured_definition/2` | `request.system`, `provider`, `model`, `params` |

None of the five names a framework. That is the starting position, and the rest
of this is where it is not quite true.

## Event by event

**`trace_started`, `state_before`, `state_after`** — neutral. A snapshot needs
`"messages"` and nothing else. The shipped adapters also write `"todos"` and
`"metadata"` because their frameworks have those ideas; nothing reads them back
out of a trace, so a provider-direct adapter omits them. *Confirmed by reading
`Payload.valid?/2` and grepping every reader: the only consumer of `"todos"` is
the fixture form, which reads a fixture's input rather than a trace.*

**`llm_message`, `llm_interaction`** — neutral in shape, with three mappings an
adapter has to make. They are mappings rather than obstacles, but they are real
work and should be written down:

- **Roles.** The contract's four are `user`, `assistant`, `system`, `tool`.
  Anthropic has neither a `system` role nor a `tool` role: the system prompt is a
  top-level parameter, and a tool result is a `user` message carrying a
  `tool_result` block. The request shape already stores `system` separately,
  which is the right call and was made for a different reason. A tool result maps
  onto a `tool`-role message with `tool_results`, and nothing is lost, because
  that is exactly how the library reads it.

- **Content parts.** A part is `%{"type" =>, "content" =>}`. Anthropic's blocks
  are `{"type": "text", "text": …}` and `{"type": "thinking", "thinking": …}` —
  the same idea under a different key. `Atelier.Transcript.text_of/1` reads
  `"content"`, and reads an unknown type as nothing rather than as its inspected
  form, so an adapter that maps the key gets the right answer and one that
  invents a new type degrades quietly instead of showing a person a struct.

- **Tool call arguments.** OpenAI sends `function.arguments` as a JSON *string*;
  Anthropic sends `input` as an object. The contract asks for a map and tolerates
  a string, which it has to: a streaming call carries partial JSON, and the
  honest record of an incomplete call is the text that arrived. *This was
  ambiguous in the contract and is now written down.*

**`tool_call`, `tool_result`, `tool_error`** — neutral. `call_id` is whatever the
provider calls its id.

**`token_usage`** — `"input"`, `"output"`, `"total"`. Anthropic reports
`input_tokens`/`output_tokens` plus cache reads and writes; OpenAI reports
`prompt_tokens`/`completion_tokens`. The first two map. **Cache tokens have
nowhere to go**, and that is a real limitation rather than a mapping: a
provider-direct Anthropic adapter cannot record the thing that most affects what
a turn cost. The map is open, so an adapter may add keys — but nothing reads
them, so the builder would not show the number. Left as a known gap, because
adding a field the shipped adapters cannot fill is worse than naming the gap.

**`error`** — neutral.

## What this found

One real defect, now fixed:

**`max_tokens` was read but never written.** `Atelier.Runs.captured_definition/2`
reads `params["max_tokens"]`, and `Atelier.Request.build/3` sends one — but
`serialize_model/1` never recorded it, so no trace has ever carried one. For
OpenAI that is a default; for Anthropic `max_tokens` is **required**, so a
provider-direct Anthropic adapter could capture a turn and then not rebuild a
request from it. The reader looked for a field the writer never wrote, and two
adapters sharing one writer is why neither noticed.

One ambiguity, now written down: whether `arguments` may be a string.

One known gap, deliberately not filled: cache token usage.

## The verdict

The format is neutral. A provider-direct adapter can produce every event, and
every reader keeps reading, given three mappings that are the adapter's own
business — roles, content-part keys, and argument encoding. Nothing in the
contract requires an agent framework, a middleware stack, or a message struct.

What it is *not* is complete: a provider feature with no equivalent in the four
roles and ten event types has nowhere to go, and cache tokens are the first
example. That is the right trade for now — the format is what four screens read,
and widening it for a field nothing renders would buy nothing.

**Reviewed against:** `Atelier.Traces.Payload`, `Atelier.Traces.Timeline`,
`Atelier.Transcript`, `Atelier.Fixtures.from_trace/3`,
`Atelier.Runs.record_captured/4` and `captured_definition/2`, at phase 4.

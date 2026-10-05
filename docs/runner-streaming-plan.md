# Streaming from the runner back to the main app

*Written against `atelier` `bd51dee` and implemented on the
`feature/runner-streaming` branches. The plan is kept as written; **As built**
below records where the implementation went another way. The user guide is §4
of `docs/remote-runner.md`.*

## As built

| The plan said | What was built | Why |
|---|---|---|
| Client module `Atelier.Stream.Socket`; sinks as modules | `Atelier.Stream` decides where an event goes (PubSub where the store is local, `Atelier.Stream.Remote` where it is not). `Atelier.Stream.Remote` batches, sheds and retries; `Atelier.Stream.Remote.Channel` is the Slipstream client | Batching, shedding and retry belong to the link, not the transport. With them in one place, the channel and HTTP become two ways to send a batch |
| HTTP when `stream: :http` is set | HTTP is the transport whenever no `stream_socket` is configured. With a socket, a batch it cannot take goes over HTTP unless `stream_fallback: false` | A runner configured with a store can always stream, and needs no extra setting. **Kept as the default by decision, 2026-10-04** |
| A per-connection rate limit | Per connection in `Atelier.Web.RunnerChannel` (`stream_rate_limit`). Over HTTP, a batch is capped at 500 events | A request is already bounded by its body |
| — | Traces record their stream id (`trace_started` meta `"stream"`), and runs started from the builder stream | The trace screen needs to know what to listen to; nothing else connects a trace to a stream id chosen by the caller |
| — | The run dialog runs fixtures off the LiveView's process (`start_async`), through hooks it attaches itself | The page has to keep rendering while the run goes. Hooks mean none of the six screens that open it needed changing |
| — | `Atelier.Test.StubRuntime` streams a word at a time; `Atelier.Runtime.LangChain.TestModel.streaming/1` streams for the conformance suite | So streaming is tested without a provider, in every package |


## The problem

A runner in a sandbox (`atelier_runner` with `Atelier.Store.HTTP`) records
**results**: runs, claims, trace batches, files. It sends nothing while an
agent is mid-reply. A host whose UI shows a reply as it is written — tokens
appearing in a chat, a composition's nodes lighting up as they start and
finish — gets nothing until the run is recorded.

Goal: an agent running in the sandbox streams what it is doing to the main app
**as it happens**, and the main app's LiveViews receive it the way they already
receive the assistant's deltas — as messages on `Phoenix.PubSub`.

```
 sandbox                                         main app
 ───────                                         ────────
 adapter callbacks ─▶ Atelier.Stream ─▶ socket ═══▶ RunnerChannel ─▶ Phoenix.PubSub ─▶ host LiveViews
                       (in-process: ─────────────────────────────────▶ Phoenix.PubSub)
```

### Decisions settled (2026-10-03)

| Question | Answer |
|---|---|
| Transport | **Phoenix Channel** (Slipstream, optional dependency), **with the HTTP-batch fallback** (§4, §6) |
| Stream id for a composition run | **The composition run's id** by default, so every driver that picks it up streams to the same topic (§2) |
| Does `tool_result` carry the result? | **Yes — redacted and truncated**, to 16 KB by default (§1) |
| Redaction | **Matches capture**: `tool_call` arguments and `tool_result` bodies go through the trace redactor when `redact` is on (§1) |
| Agents a host builds itself | **Stream too**: `build_agent/2` accepts `stream:` (§2) |
| Live streams in the builder | **In scope** (§7, phase 5) |

**Transport: a Phoenix Channel, for fan-out: PubSub.** The runner holds one
WebSocket to the main app, joins a channel, and pushes events. The channel
re-broadcasts each event on the main app's PubSub. Next to the database there
is no socket: events go straight to the local PubSub. Either way, a consumer
subscribes to one topic and cannot tell where the agent ran.

## What a stream is, and is not

- **Best-effort and ephemeral.** Nothing in a stream is stored. The run and
  its trace remain the record. Lost deltas cost a flicker in a UI, never data,
  so there is no replay, no acknowledgement and no retry beyond reconnecting.
- **Ordered per stream.** Each event carries a `seq`. A consumer can detect a
  gap (and the runner says when it shed events — see §5).
- **Ended by an authoritative event.** `done` (or `error`) closes a stream.
  A consumer that cares about the exact final text reads the recorded run
  after `done`, rather than trusting its concatenation of deltas.
- **Not a browser API.** Atelier broadcasts to the host's PubSub; who may
  watch which stream is the host's business, exactly as with every other
  screen. Nothing here puts a token into a browser.

---

## 1. The event format (`atelier_spec`)

A new `Atelier.Stream.Event`, beside `Atelier.Traces.Payload`, because it is a
wire format every adapter must produce and every consumer reads:

```elixir
%Atelier.Stream.Event{
  stream: "conv-123",          # who is listening — chosen by the caller
  seq: 17,                     # per stream, from the emitter
  run_id: "…", node_id: "plan", iteration: 1,   # where it came from, when known
  type: :delta,                # see below
  data: %{"text" => "Hel"},
  at: ~U[…]
}
```

| `type` | `data` | When |
|---|---|---|
| `started` | `%{"agent_key", "mode"}` | a run began |
| `delta` | `%{"text"}` | the model produced text |
| `thinking` | `%{"text"}` | a reasoning part, for hosts that show it |
| `tool_call` | `%{"name", "call_id", "arguments"}` | the model asked for a tool |
| `tool_result` | `%{"name", "call_id", "ok?", "result", "truncated?"}` | it answered; `result` redacted and capped (below) |
| `message` | `%{"text", "usage"}` | one assistant message, whole |
| `node` | `%{"event" => "started" \| "completed" \| "gated" \| "failed" \| "repairing"}` | a composition node changed |
| `gap` | `%{"dropped" => n}` | the emitter shed `n` events under load |
| `done` | `%{"status"}` | the run (or composition run) finished or parked |
| `error` | `%{"message"}` | it failed |

JSON on the wire, with string keys, the same way trace payloads travel.
`valid?/1`, for adapter suites.

**Redaction and size.** When the `redact` switch is on — the same switch, and
the same `Atelier.Traces.Redactor`, capture uses — `tool_call` arguments and
`tool_result` bodies are redacted before they are emitted. A `tool_result`
body is then capped at `stream_result_bytes` (default 16 KB); a longer one is
cut there and marked `"truncated?" => true`. The full, redacted result is in
the trace as always. Deltas are model text and are not redacted, matching
capture.

## 2. Asking for a stream (`atelier_runner`)

One option, accepted everywhere something runs:

```elixir
Atelier.Runner.run(subject, definition, input, stream: "conv-123")
Atelier.Runner.run_composition(version, input, stream: "build-42")
Atelier.Runner.build_agent("support", stream: "conv-123")   # host-run agents too
```

`stream: true` means "use the run's own id", which the caller can read back to
subscribe. No `:stream` means no streaming and no cost.

**A composition run streams to its own id unless told otherwise.** The stream
id is written into the run's `execution` when it starts (`execution["stream"]`),
so every later `drive/2`, `advance/2`, `approve/3` or retry — including from an
`Atelier.Engine.Driver` picking the run up in another job, on another runner —
streams to the same topic without being passed anything. A host subscribes once,
to the composition run's id, and sees the whole run.

**`Atelier.Stream`** — the one entry point the rest of the runner calls:

- `emit(stream, type, data, meta)` — numbers it, and hands it to the sink.
- `sink/0` — chosen like the store: `Atelier.Stream.PubSub` where the host's
  PubSub is configured (in-process), `Atelier.Stream.Socket` where the store is
  remote, or nothing.
- `topic(stream)` — `"atelier:stream:" <> stream`.
- `subscribe(stream)` — for a consumer; messages arrive as
  `{:atelier_stream, stream, %Atelier.Stream.Event{}}`.

**Where events come from:**

- `Atelier.Runs.Execution.run/4` passes an `:on_event` function into the
  runtime's options when `:stream` is set, and emits `started`, `done` and
  `error` itself.
- `Atelier.Engine` emits `node` events from the same points that already call
  `Atelier.Engine.Host.on_node/4`, and passes the stream into each node's run
  with `node_id` and `iteration` filled in, so one subscription follows a
  whole composition.
- `Atelier.Runtime.build/2` passes `:on_event` through, so a host that builds
  and executes its own agent still streams through the same sink.

## 3. The runtime port, and the two adapters

`Atelier.Runtime` gains one documented option, `:on_event` — a 1-arity
function handed `{type, data}` — and a capability flag,
`capabilities().streaming`. An adapter that cannot stream ignores the option
and says so; nothing fails.

- **`atelier_langchain`**: `on_llm_new_delta` → `delta` / `thinking`;
  `on_message_processed` → `message`; `on_tool_call_identified` /
  `on_tool_response_created` → `tool_call` / `tool_result`. These are chain
  callbacks it already registers for capture (`Capture.callbacks/1`), so it is
  one more handler in the same list. Sets the model's `stream: true` when
  `:on_event` is given and the definition did not say otherwise.
- **`atelier_sagents`**: the same callbacks, through the `:callbacks` list the
  adapter already merges with the middleware's (`Middleware.collect_callbacks/1`).
- **`Atelier.Test.RuntimeConformance`** gains: with `:on_event` and a model that
  streams, `delta` events arrive in order, their text joins to the final
  message, and a `message` event follows them. The test models
  (`Atelier.Runtime.LangChain.TestModel`) learn to emit deltas.

The builder's assistant already streams through framework callbacks of its
own; it moves onto `:on_event` once it exists, so there is one streaming path,
not two.

## 4. The socket (`atelier_web` serves it, the runner connects)

**Server — `Atelier.Web.RunnerSocket` and `Atelier.Web.RunnerChannel`.**
A socket is mounted in the host's **endpoint**, not its router (that is how
Phoenix sockets work):

```elixir
# lib/my_app_web/endpoint.ex
socket "/atelier/runner_socket", Atelier.Web.RunnerSocket,
  websocket: [connect_info: [:x_headers]], longpoll: false
```

- `connect/3` authenticates with `Atelier.RunnerKeys` — the same named keys as
  the runner API — from an `x-atelier-runner-key` header (falling back to a
  `key` connect param for clients that cannot set headers). Closed, like the
  API, until a key is configured. The key's name is assigned to the socket.
- One channel topic per runner connection, `"runner:" <> name`; the runner
  pushes `"events"` with a batch. The channel validates each with
  `Atelier.Stream.Event.valid?/1`, stamps the runner name, and broadcasts it on
  `Atelier.Stream.topic(event.stream)` with `Phoenix.PubSub.broadcast/3`.
- **A runner can publish only to `atelier:stream:*`.** The channel builds the
  topic from the event's stream id; a runner never names a PubSub topic.
- Stream ids are bounded (length, characters), and a per-connection rate limit
  sheds over a ceiling, so a misbehaving runner cannot flood the host's PubSub.

**Client — `Atelier.Stream.Socket`**, started by `Atelier.Runner.Supervisor` only
where the store is remote and `config :atelier_runner, stream_socket:` is set:

```elixir
config :atelier_runner,
  stream_socket: "wss://my-app.fly.dev/atelier/runner_socket/websocket"
  # the key is the store's
```

- Built on **Slipstream** (a maintained Phoenix-channels client: reconnect with
  backoff, heartbeats, rejoin), as an **optional dependency** — a runner that
  does not stream does not install a WebSocket client. The alternative,
  a hand-rolled client on `mint_web_socket`, is smaller but makes us own the
  channel protocol, heartbeats and reconnection; not worth it for v1.
- **Coalesces deltas**: buffers for up to 30 ms or 4 KB, then pushes one
  `"events"` batch. Tokens arrive at the UI in small bursts instead of one
  frame per token, and the socket stays quiet between them.
- **Bounded buffer**: while disconnected or slow, it holds at most
  `stream_buffer` events (default 2,000); past that it drops the oldest
  `delta`/`thinking` events — never `done`, `error`, `node` or `message` — and
  emits one `gap` with the count when it can send again.
- **Never blocks the agent**: `emit/4` is a cast; a sink that is down drops.
- Same URL rule as the store: plain `ws://` only to a private host
  (`*.internal`, `*.flycast`, localhost) unless `allow_insecure: true`.

**Why a channel and not PubSub directly, or HTTP?**

| Option | Why not (as the transport) |
|---|---|
| Join the main app's Erlang cluster and use PubSub directly | A sandbox should not be a trusted node: distribution gives full RPC into the host. Also needs clustering across Fly sprites. |
| `POST /v1/streams/events` batches on the runner API | Works and needs no new dependency, but a request per batch adds latency and per-request overhead at token rates. **Kept as the fallback** (§6). |
| Server-sent events | Wrong direction — the runner is the producer. |
| Phoenix Channel | One authenticated, multiplexed, long-lived connection; Phoenix already runs it; Slipstream handles reconnects. **Chosen.** |

## 5. Load, loss and ordering

- `seq` is per stream, assigned in `Atelier.Stream.emit/4` (a counter keyed by
  stream in the emitting node; streams are single-producer in practice — one
  run's agent — and a composition's fan-out shares the composition stream with
  per-node `node_id`, so consumers order by `(node_id, seq)` there).
- Shedding happens in exactly one place, the socket client, and always
  announces itself with `gap`.
- Main-app side, broadcasting is fire-and-forget. A slow LiveView has its own
  mailbox; that is the host's concern, as with every PubSub message.

## 6. Fallback: HTTP batches

`POST /v1/streams/events` on `Atelier.Web.RunnerAPI`, same body shape as the
channel's `"events"` push, same validation and broadcast. `Atelier.Stream.Socket`
uses it when `stream_socket:` is unset but `stream: :http` is (or when the
socket cannot connect and `stream_fallback: true`). Cheap to add because the
validation and broadcast are shared with the channel — one module,
`Atelier.Web.StreamRelay`, used by both.

*Decided after building (2026-10-04): HTTP is the default rather than opt-in.
A runner with no `stream_socket` streams over the runner API without a
`stream:` setting, which does not exist. See **As built**.*

## 7. In the builder

**In scope.** The builder is the first consumer and the end-to-end proof:

- **Trace screen** (`TraceShowLive`): while the trace's run is live, subscribe
  to its stream and show deltas appending to the current turn, tool calls as
  they happen, and results as they return; on `done`, reload the recorded
  trace and drop the live view. A `gap` shows as a small "some output was not
  shown live" note.
- **Composition-run screen**: subscribe to the composition run's id and update
  each node's state (`started`, `completed`, `gated`, `failed`, `repairing`)
  in place, with the running node's text streaming beneath it.
- **Runs started from the builder** (the testing screen's run modal) pass
  `stream:` and show the reply as it is written.
- Nothing new to authorize: these screens already decide who may see a run,
  and the stream shows nothing the recorded trace will not.

## 8. Phases

1. **Format and in-process streaming.** `Atelier.Stream.Event` in
   `atelier_spec`; `Atelier.Stream` with the PubSub sink in `atelier_runner`;
   `:stream` on `run/4`, the engine and `build/2`; `:on_event` in both adapters;
   conformance additions. *Done when* a host running next to its database can
   subscribe and watch tokens and node events.
2. **The relay.** `Atelier.Web.StreamRelay`, `RunnerSocket`, `RunnerChannel`,
   and the HTTP fallback endpoint, with `Phoenix.ChannelTest` coverage: auth,
   closed-until-keyed, topic confinement, validation, rate limit.
3. **The runner client.** `Atelier.Stream.Socket` on Slipstream (optional dep),
   coalescing, bounded buffer and `gap`, reconnect. Tested against a real
   endpoint in `atelier_web`'s suite, the way the HTTP store is: a runner
   process with `Atelier.Store.HTTP` and the socket, a composition run, and a
   test process subscribed on PubSub receiving `node` and `delta` events in
   order, then `done`.
4. **The examples.** `hello_agent` mounts the socket; `hello_runner` streams a
   greeting; `hello_agent`'s `/greet` page shows tokens arriving from the
   runner.
5. **The builder** (§7): live trace, live composition run, and streaming runs
   from the testing screen, with LiveView tests that drive a run and assert the
   page updates before `done`.
6. **Docs**: a "Streaming" section in `docs/remote-runner.md`, README config
   keys (`stream_socket`, `stream_buffer`, `stream_result_bytes`,
   `stream_fallback`), CHANGELOG.

## 9. Open questions

None outstanding; the decisions are in the table at the top. Two things to
watch during the build:

- **Slipstream's footprint** — it is optional, so a runner that does not
  stream never installs it; check what it brings in before committing to it.
- **The 16 KB result cap** against real tool output: large enough to be
  useful in a UI, small enough that one tool call is not the bulk of a frame.

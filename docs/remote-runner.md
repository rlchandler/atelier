# Running agents without the database

Atelier normally runs agents next to the database: the host's application
resolves a definition, runs it, and records the run and its trace through its
own Repo. Sometimes the agent has to run somewhere else — a Fly sprite, a
sandboxed VM, a CI box — that can make outbound HTTPS calls and write to its
own disk, and cannot reach Postgres.

For that, the part of Atelier that runs things ships on its own as
**`atelier_runner`**, and reads and writes through **`Atelier.Store`**. Next to
the database the store is `Atelier.Store.Ecto`, which is the default and needs no
configuration. In a sandbox it is `Atelier.Store.HTTP`, which calls the **runner
API** that the host's application serves. Both run the same code, so a run
recorded from a sandbox is numbered, claimed, traced and checked exactly the way
an in-process one is.

```
 sandbox (no database)                         host (has the database)
 ─────────────────────                         ───────────────────────
 your tools, your Engine.Host                  atelier + atelier_web
 atelier_runner + atelier_sagents              Atelier.Web.RunnerAPI
 Atelier.Store.HTTP  ── HTTPS + bearer key ──▶ Atelier.Store.Ecto ──▶ Postgres
```

`atelier_examples/hello_runner` is the smallest complete runner, and
`atelier_examples/hello_agent` is the host it talks to.

---

## 1. The host: serve the runner API

**Mount it** in your router, outside any pipeline that expects a browser
session — a runner has no cookie and no CSRF token:

```elixir
defmodule MyAppWeb.Router do
  use MyAppWeb, :router
  use Atelier.Router

  scope "/" do
    atelier_runner_api "/atelier/api/runner"
  end
end
```

**Give it keys.** The API answers 404 to everything until one is configured.
Each key has a name, and the name is recorded on everything a request made with
it writes — runs, node claims, test runs, uploaded files — so a record says
which runners executed it:

```elixir
# config/runtime.exs
config :atelier,
  runner_keys: [
    build_pool: System.get_env("ATELIER_RUNNER_KEY_BUILD"),
    build_pool_next: System.get_env("ATELIER_RUNNER_KEY_BUILD_NEXT")
  ]
```

A key shorter than 16 bytes, or `nil`, is not a key. To rotate one, add the new
key under a second name, redeploy the runners with it, then remove the old one.

**Or issue your own.** A key in config lives as long as the config does. A
host that starts a sandbox for one run, and would rather the credential it hands
over expire with that run, implements `Atelier.RunnerKeys.Verifier`:

```elixir
defmodule MyApp.RunTokens do
  @behaviour Atelier.RunnerKeys.Verifier

  @impl true
  def verify(token) do
    case Phoenix.Token.verify(MyAppWeb.Endpoint, "runner", token, max_age: 3600) do
      {:ok, run_id} -> {:ok, "sandbox/run:#{run_id}"}
      {:error, _} -> :error
    end
  end
end

config :atelier, runner_key_verifier: MyApp.RunTokens
```

A token is checked against `runner_keys:` first; only one none of them matches
reaches `verify/1`. The name it answers is recorded on writes exactly as a key's
name is. With a verifier configured the API is served even with no keys.

**Migrate to v25.** Running agents remotely needs columns and tables that v1
does not have:

```elixir
defmodule MyApp.Repo.Migrations.AtelierV25 do
  use Ecto.Migration
  def up, do: Atelier.migrate(to: 25)
  def down, do: Atelier.migrate(down_to: 1)
end
```

What a runner key can do is limited to the API's endpoints: read definitions,
composition versions, fixtures, tool contracts and suite manifests, and write
runs, claims, trace events, files and test runs. It cannot draft, publish,
approve, author a case or a fixture, approve a cassette, or read a trace.
`Atelier.Web.RunnerAPI` lists every endpoint.

---

## 2. The sandbox: a runner project

**Dependencies.** The runner and an adapter, and nothing that needs a
database:

```elixir
defp deps do
  [
    {:atelier_runner, "~> 0.1"},
    {:atelier_sagents, "~> 0.1"}
  ]
end
```

**Configuration** goes under `:atelier_runner`, because a sandbox has no
`:atelier` application to configure. (Atelier reads every key from
`:atelier_runner` first and `:atelier` second.)

```elixir
# config/runtime.exs
config :atelier_runner,
  store:
    {Atelier.Store.HTTP,
     base_url: System.fetch_env!("ATELIER_RUNNER_URL"),
     key: System.fetch_env!("ATELIER_RUNNER_KEY")},
  runtime: Atelier.Runtime.Sagents,
  tools: [MyApp.Tools.WriteTerraformFile, MyApp.Tools.RunOpentofu],
  files: MyApp.AgentFiles,
  providers: [
    anthropic: [
      module: LangChain.ChatModels.ChatAnthropic,
      api_key: {:system, "ANTHROPIC_API_KEY"}
    ]
  ],
  capture: true
```

**Supervision.** `Atelier.Runner` starts what the runner needs: the trace
Collector, the observability sync, the file uploader, and a cache of what it
read from the API.

```elixir
children = [Atelier.Runner]
```

**Running things** goes through `Atelier.Runner`, which is the part of the
`Atelier` facade that runs agents:

```elixir
{:ok, agent} = Atelier.Runner.build_agent("support", agent_id: conversation_id)

version = Atelier.Runner.composition("infra_build")
{:ok, run} = Atelier.Runner.run_composition(version, %{"request" => request})
```

`mix atelier.test` runs the regression suite from a sandbox the same way it
does next to the database.

### What the sandbox has to bring itself

The runner runs your code, so your code has to be in the sandbox's build:

- **Tool implementations.** This is usually the reason for the sandbox: a tool
  that writes Terraform writes it to the sandbox's disk.
- **`Atelier.Engine.Host` and `Atelier.Engine.Driver`**, if you use them. If
  their callbacks read your own tables, they need your own API in the
  sandbox. Atelier cannot pass your schema through.
- **`Atelier.Files`, `Atelier.Correlation.Links`, a context registry** —
  whatever your configuration names.
- **Provider credentials.** The sandbox calls the model provider directly.

---

## 3. What changes when the store is remote

**Definitions are cached for 30 seconds.** A publish is broadcast over the
host's PubSub, which cannot reach a sandbox. Instead, a definition the runner has
read expires after `definition_ttl` (default 30 seconds) and is read again with
`If-None-Match`. Usually the answer is a 304 and no body. A composition run is
pinned to the agent versions its composition version names, so a publish
mid-run never changes a running composition; a suite run reads its definition
once, from its manifest.

**If the host is unreachable, the runner degrades instead of failing.** A
definition read that fails serves the one the runner last read, and is retried
after another TTL rather than on every call. If nothing has been read yet, the
`:fallback` the caller passed is used. If the store stops answering during a
composition, `run_composition/3` and `drive_composition/2` return
`{:error, :unavailable}` and leave the run as stored, with no half-recorded node.
Call `drive_composition/2` again when the host is back.

**Observability switches** flipped on the host (`Atelier.Observability.set/2`)
reach the runner on the same 30-second cadence (`sync_interval`).

**Files that tools write are uploaded.** If you configure `Atelier.Files`, the
runner reads every file a tool call wrote and uploads it under its trace and run.
The builder shows the file from the host's disk if it is there, then the upload
(marked "uploaded by the runner"), then what the call was asked to write. On the
host, `Atelier.Blobs` stores the bytes, in the database by default:

```elixir
config :atelier,
  blobs: MyApp.TigrisBlobs,       # optional: your own Atelier.Blobs over object storage
  max_file_bytes: 10_000_000      # larger files are skipped, and the log says so
```

The bytes of uploaded files are not redacted. Uploaded files are pruned with
traces (`Atelier.prune_traces/1`).

**Several runners can drive one run.** Every write the engine makes is checked
against the run's `lock_version`. A runner that loses a race reads the run
again and re-applies its change. A node is claimed in a transaction holding the
composition run's row lock, so exactly one runner executes each node visit.
Either runner can pick up a run the other started. `Atelier.Test.StoreConformance`
holds both stores to these guarantees.

**Retries are safe.** `Atelier.Store.HTTP` repeats a request after a network
failure or a 5xx only when repeating it cannot do something twice: reads, a run
recorded under its own id, a claim carrying its own id, trace events (idempotent
on `(trace_id, seq)`), test runs and files. An update to a run is never retried
blindly. It fails as `{:error, :unavailable}`, and the engine stops where it is.

---

## 4. Streaming what the agent is doing

A run, a composition or an agent you build yourself can **stream** what it
does as it does it — the reply token by token, tool calls, composition nodes
starting and finishing — to the host's PubSub, from wherever it runs:

```elixir
# in the sandbox (or anywhere)
Atelier.Runner.run(subject, definition, input, stream: "conv-123")
Atelier.Runner.run_composition(version, input, stream: true)   # the run's own id
{:ok, agent} = Atelier.Runner.build_agent("support", stream: "conv-123")
# … execute it, then close the stream yourself:
Atelier.Stream.done("conv-123")

# in the host — a LiveView, say
Atelier.Stream.subscribe("conv-123")

def handle_info({:atelier_stream, "conv-123", %Atelier.Stream.Event{type: :delta} = e}, socket),
  do: {:noreply, update(socket, :reply, &(&1 <> e.data["text"]))}
```

Events are `Atelier.Stream.Event`s: `started`, `delta`, `thinking`,
`tool_call`, `tool_result`, `message`, `node`, `gap`, and a closing `done` or
`error`. A composition run keeps its stream on the run, so every later drive —
another job, another runner, an `Atelier.Engine.Driver` — streams to the same
place without being told.

**How events reach the host.** Next to the database they go straight onto
PubSub. From a sandbox, `Atelier.Stream.Remote` batches them (every 30 ms) and
sends them one of two ways:

- **Over a Phoenix channel**, when the runner installs
  [`slipstream`](https://hex.pm/packages/slipstream) and names the host's
  runner socket. The host mounts the socket in its **endpoint**:

  ```elixir
  # the host's endpoint
  socket "/atelier/runner_socket", Atelier.Web.RunnerSocket,
    websocket: [connect_info: [:x_headers]], longpoll: false
  ```

  ```elixir
  # the sandbox
  config :atelier_runner,
    stream_socket: "wss://my-app.fly.dev/atelier/runner_socket/websocket"
  ```

  It authenticates with the runner's existing key, and reconnects with backoff.
- **Over the runner API** (`POST /v1/streams/events`), otherwise — and for any
  batch the channel cannot take while it reconnects, unless
  `stream_fallback: false`. No extra dependency; a request per batch.

**What a stream promises.** Best effort. Nothing in it is stored; the run and
its trace are the record. When the runner cannot keep up it drops the oldest
`delta`/`thinking` events — never `done`, `error`, `node`, `message` or a tool
event — and sends a `gap` with the count. A listener that needs the exact final
text reads the recorded run after `done`.

**What leaves the agent.** `tool_call` arguments and `tool_result` bodies are
redacted when the `redact` switch is on, as capture redacts them, and a result
is cut at `stream_result_bytes` (16 KB). The host's channel accepts at most
`stream_rate_limit` events a second per connection (2,000), and a runner can
publish only to `atelier:stream:*` topics — never a topic it names itself.

**In the builder**, the trace screen, the composition-run screen and the run
dialog show a live run's stream as it arrives, then the record once it is done.

---

## 5. On Fly.io

**Reaching the host.** Use whichever of these the sandbox can reach:

- **Fly's private network.** For example
  `http://my-app.internal:4000/atelier/api/runner`, or a Flycast address.
  Plain HTTP is accepted for `*.internal`, `*.flycast` and localhost, because the
  traffic stays on the private network. The key is still required.
- **The host's public HTTPS hostname.** For example
  `https://my-app.fly.dev/atelier/api/runner`. `Atelier.Store.HTTP` refuses to
  send its key over plain HTTP to a public host unless you set
  `allow_insecure: true`.

If you serve the API publicly but want only private callers to reach it, mount
it on a separate endpoint or Fly service that is only exposed privately. Atelier
has no network allow-list of its own; the key is the gate.

**Secrets.** On the host: `fly secrets set ATELIER_RUNNER_KEY_BUILD=...`. On the
runner: `ATELIER_RUNNER_URL`, `ATELIER_RUNNER_KEY` and the provider keys.

**Pause and resume.** A sandbox that pauses and later resumes is safe: its
cached definitions are older than the TTL, so the first resolve after resuming
re-reads them. A composition it was driving is in the database exactly as its
last successful write left it, so `drive_composition/2` continues from there.

**Wire format.** On its first sync, the runner asks the host which wire format
it speaks (`GET /v1/describe`) and stops if it differs from its own. Deploy the
host before its runners when the format changes. If the host is down when the
runner boots, the runner logs a warning and keeps waiting rather than crashing.

**Cost of the network.** Every store request emits
`[:atelier_runner, :store, :request]` telemetry with its duration, method, path
and status. A composition node costs a handful of requests, which is small next
to a model call.

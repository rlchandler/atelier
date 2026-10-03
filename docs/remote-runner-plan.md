# Running agents away from the database: `atelier_runner` and the runner API

*Written against `fb7e16b` and implemented on the `feature/remote-runner`
branches of every repository. The plan is kept as written so the reasoning
stays readable; **"As built"** directly below records where the
implementation went another way, and why. The user guide is
`docs/remote-runner.md`.*

## As built

| The plan said | What was built | Why |
|---|---|---|
| The runner owns a split module's name; the control-plane half is renamed | A module that moves whole keeps its name. A mixed module keeps its name in `atelier` and delegates to a new run-path half in the runner: `Atelier.Runs.Execution`, `Atelier.Tools.Implementations`, `Atelier.Middleware.Implementations`, `Atelier.Tests.Playback`. `Atelier.Config` moved whole, because it only reads application env | No caller in `atelier`, `atelier_web` or a host renames anything. Only the adapters, which cannot see `atelier`, name the new halves |
| A `V2` migration | **v25**, `Atelier.Migrations.V25` | v2 through v24 were squashed into v1. A host's old `to: 2` must keep meaning "part of v1" |
| The server allocates trace `seq`; events carry client ids | The Collector still numbers events, and a batch is idempotent on `(trace_id, seq)`, which the unique index already enforces | The same guarantee with no new column and no change to the event format |
| Optimistic locking for multi-driver safety | Optimistic locking, **plus** a claim decided in one transaction holding the composition run's row lock, **plus** a rule that a node whose answer is recorded but not yet merged is taken | The conformance suite found two races that let two drivers run one node: the first in-process, the second only over HTTP |
| — | A claim carries an id chosen by the runner | A claim retried after a lost response returns the claim that landed, instead of `:taken` |
| `PUT /v1/runs/:id/files/*path` | `PUT /v1/files?path=&trace_id=&run_id=` | A file is keyed by its trace, and the run id can be unknown |
| The quarantine sweep runs after `POST /test_runs` | Not added | Nothing runs the sweep automatically in-process either. Adding it only on the remote path would make the two behave differently |
| Gzip request bodies | Not done | A host's endpoint parses JSON before the router sees it, so a gzipped body fails there. Trace batches are bounded by the Collector's batch size |
| Boot check: refuse an incompatible wire format | The URL check runs in `init`; the wire check runs on the first sync | A boot must not wait on the network. A mismatch still stops the runner, by failing its sync process until the supervisor gives up |
| A Credo-style check that the run path never calls `Config.repo!/0` | `test/atelier/store_tripwire_test.exs`, which drives the whole run path with a Repo that records any call not made through the store, plus `atelier_runner`'s own boundary test | A test that runs the code catches what a pattern match on source would miss |

The packages and what they depend on:

```
atelier_spec    → jason
atelier_runner  → atelier_spec, ecto, phoenix_pubsub, req, telemetry
atelier         → atelier_spec, atelier_runner, ecto_sql, …
atelier_web     → atelier, phoenix, phoenix_live_view
atelier_langchain, atelier_sagents → atelier_runner (atelier only in :test)
```

The modules that moved to `atelier_runner` are the ones in §3 below, with two
differences in the schemas. `Trace` and `TraceEvent` stayed in `atelier`,
because the Collector sends plain maps and only the server writes rows.
`Agent`, `Version` and `Composition` moved, because `Atelier.Subject` matches
on them. New in the runner: `Atelier.Runner` (the facade and child spec),
`Atelier.Store.HTTP` with `Atelier.Store.Wire` (the one codec both ends use),
`Atelier.Runner.Sync`, `Atelier.Files.Uploader`, and
`Atelier.Test.StoreConformance`. New in `atelier`: `Atelier.Store.Ecto`,
`Atelier.Blobs`, `Atelier.Blobs.Database`, `Atelier.RunnerKeys`, and
`Atelier.Test.StoreWorld`. New in `atelier_web`: `Atelier.Web.RunnerAPI` and
the `atelier_runner_api/1` router macro. New in `atelier_examples`:
`hello_runner`.


## The problem

A host wants to run its agents inside a Fly.io sprite. The sprite is a sandbox:
it can make outbound HTTPS calls, it has a filesystem the agent's tools can
write to, and it cannot reach the host's Postgres. Today every part of Atelier
that runs an agent reaches the database directly through `Config.repo!()` —
resolving a definition, recording a run, claiming a composition node, writing
a trace. None of that works in the sprite.

The goal:

1. **A separate Mix dependency**, `atelier_runner`, containing everything needed
   to *run* agents and compositions, and nothing that needs a database. It does
   not depend on `ecto_sql`, a Repo, or Postgrex.
2. **A REST API** served by the main Atelier application (the one with the
   database), which `atelier_runner` calls for every read and write it used to
   make against the Repo.
3. **One configured base URL** (plus a key) is all the sprite needs:

   ```elixir
   # In the sprite
   config :atelier_runner,
     store: {Atelier.Store.HTTP, base_url: "https://myapp.internal/atelier/api/runner/v1",
                                 key: System.fetch_env!("ATELIER_RUNNER_KEY")},
     runtime: Atelier.Runtime.Sagents
   ```

   ```elixir
   # In the main app — unchanged, except that the store is the default
   config :atelier, repo: MyApp.Repo, pubsub: MyApp.PubSub,
     runner_keys: [System.fetch_env!("ATELIER_RUNNER_KEY")]
   ```

The main app keeps running agents in-process exactly as it does now. The sprite
runs the same code with a different store behind it.

### Decisions settled (2026-10-02)

| Question | Answer | Where it lands |
|---|---|---|
| May several sprites drive one composition run? | **Yes, supported.** Optimistic locking on runs. | §4.3 |
| How fresh must a sprite's definitions be after a publish? | **Within ~30 s.** TTL plus conditional `GET`; no event stream. | §5 |
| How do the main app's screens see files tools wrote in the sprite? | **An upload endpoint**, not capture into the trace. | §7 |
| Where are uploaded files stored? | **A host-supplied port** (`Atelier.Blobs`), with a database-backed default. | §7 |
| How does a sprite authenticate? | **Named static keys**, the name recorded on what each key writes. | §4.4 |
| Private network or public HTTPS? | **Both, configurable.** The plan assumes nothing about the URL. | §4.4 |
| Test suites in the sprite? | **In scope now.** | §1, §4, §8 |
| Where does the API ship from? | **`atelier_web`**, next to transfer. | §4.2 |

---

## 1. What the runner actually touches

The run path, traced from the code. This is the complete list of database
contact a remote runner has to replace; every row becomes either an API call or
something computed locally.

| Caller | What it does to the database | Becomes |
|---|---|---|
| `Resolver.resolve/2` → `Definitions.active_definition/1` | reads agent + live version | `GET /agents/:key/definition` |
| `Resolver` (`:version`) → `Definitions.get_version/2` | reads a published version | `GET /agents/:key/versions/:n` |
| `Resolver` (`:composition`) → `Compositions.node_definition/2` | reads composition, live version, then the node's agent | `GET /compositions/:key/nodes/:agent_key/definition` |
| `Resolver.invalidate/1`, `CacheInvalidator` | PubSub, not DB — but PubSub does not reach the sprite | conditional `GET` + TTL (see §5) |
| `Compositions.active_version/1`, `Compositions.version/1`, `Engine.topology/1` | reads a composition version's topology | `GET /compositions/:key/active`, `GET /composition_versions/:id` |
| `Engine.start/3` | inserts the composition run (with `next_seq`) | `POST /composition_runs` |
| `Engine.claim` → `next_iteration/2`, `insert_claim/4`, `seq_race?/1` retries | computes iteration, inserts the node run, relies on the unique index to say "taken" | `POST /runs/:id/claims` — **one server-side operation** |
| `Engine.claimed_node_ids/1`, `predecessor_run_ids/2`, `node_runs/1` | reads child runs | `GET /runs/:id/children?status=…&node_id=…` |
| `Engine.save/2`, `reload/1`, `apply_result/4`, `fail/4`, `rewind/3` | read-modify-write of `runs.execution` and `status` | `GET /runs/:id`, `PATCH /runs/:id` with `If-Match` (see §4.3) |
| `Runs.run/4` → `next_seq/1`, `label_for/3`, `insert/1`, `close/2` | allocates `seq`, counts samples for the label, upserts the run row by client-chosen id | `PUT /runs/:id` (server allocates `seq` and label) |
| `Runs.run/4` with a `%Fixture{}`, `Runs.fork/3` | reads a fixture | `GET /fixtures/:id` |
| `Runs.mode_refusal/3` → `Tools.not_invocable/1` | reads tool contracts | `GET /tools/contracts?names=a,b` |
| `Traces.Collector` → `Traces.write_batch/1`, `next_seq/1`, `record_drops/2` | inserts events, upserts trace rollups, reads max seq | `POST /traces/events`, `POST /traces/:id/drops` |
| `Traces.Collector` broadcast | PubSub to the live screens | done **server-side** after the ingest write |
| `Observability` switches | `:persistent_term` + PubSub | `GET /observability/settings`, polled (see §5) |
| `Files` read-back for the screens | reads the tool's output from local disk | `PUT /files/…` from the sprite (see §7) |

**Suite runs.** `Tests.Runner.run_suite/3`, `run_tool_suite/1` and
`mix atelier.test` run in the sprite too, so their reads and writes join the
table:

| Caller | What it does to the database | Becomes |
|---|---|---|
| `mix atelier.test` → `Definitions.list_agents/0`, `Tools.list/0`, `Compositions.list/0`, `Tests.list/1` | finds every subject with a case | `GET /suites` |
| `Tests.list/1`, `Tests.list_tool_cases/1` | reads the subject's cases | `GET /suites/:subject` (the manifest) |
| `Tests.current_revision/1` | reads, and **mints** if missing, the suite revision | done by the server when it builds the manifest |
| `Runner.fixture_for/1` → `Fixtures.get/1` | reads each case's fixture | inlined in the manifest |
| `mix atelier.test` → `Definitions.active_definition/1`, `Compositions.active_version/1` | what the suite runs against | inlined in the manifest, with its content hash |
| `Runner.do_run_suite/6`, `run_tool_suite/1` → `TestRun` insert, `store_result/2` × N | writes the test run, then one row per result | `POST /test_runs` — run and results **in one transaction** |
| `Tools.Invocation.run/1` → `Runs.next_seq/1`, `Runs.insert/1` | records a tool case's run | `PUT /runs/:id`, as any other run |

`Budget`, `Assertion`, and `Cassette.playable?/1`, `stale?/2` and `play/1` read
only the case they are handed, so they move unchanged. Recording and approving
a cassette (`Cassette.record/3`, `approve/3`) are reviewer actions and stay in
the main app; so does `Quarantine`, which the server runs over results after
`POST /test_runs` lands rather than the sprite deciding it.

Things on the run path that **do not** touch the database and move unchanged:
`Atelier.Request`, `Engine.State`, `Engine.Node` (apart from what it calls),
`Compositions.Topology`, `Compositions.Condition`, the patterns' runtime halves,
`Tools.Modules`/`Middleware.Modules` (registries read config, not tables),
`Traces.Capture`, `Traces.Redactor`, `Traces.Payload`, `Correlation`,
`Correlation.Ambient`, `Observability.middleware/1`, `Runtime`, `Files`.

Things that stay in the main app and are never needed by a runner: drafts,
change requests, publish, activations, authoring test cases and fixtures,
recording and approving cassettes, quarantine, bundles, transfer, environments,
the assistant, the screens, migrations.

> **Verify during Phase 1.** This table was built by reading the run path, not
> by instrumenting it. Phase 1's first step is a test that runs the suite's
> composition and agent cases with the Repo replaced by a process that fails on
> any call, and every failure it reports is a row this table is missing.

---

## 2. The shape of the answer

Three decisions carry the plan. Each has a recommendation and the reason for it.

### Decision A — A store port, not "the runner calls the REST client directly"

Introduce **`Atelier.Store`**, a behaviour covering exactly the operations in
§1, with two implementations:

- `Atelier.Store.Ecto` — today's code, moved behind the port. Lives in `atelier`.
- `Atelier.Store.HTTP` — calls the runner API with `Req`. Lives in `atelier_runner`.

The engine, `Runs.run/4`, the resolver and the collector call `Store`, never a
Repo and never an HTTP client. The main app runs on the Ecto store, the sprite on
the HTTP store, and the engine cannot tell. This is the same move the library
already made for runtimes (`Atelier.Runtime`) and it gets the same benefit: one
conformance suite proves both implementations agree (§6).

The REST controllers on the server are then thin: decode, call
`Atelier.Store.Ecto`, encode. There is no second implementation of "claim a
node" to drift from the first.

### Decision B — Operations are coarse and server-authoritative

The current code does several things as *read, compute in Elixir, write, and let
the unique index catch the race*: `next_seq`, `next_iteration`, the claim and its
`seq` retry loop, the trace `next_seq`. Over a network every one of those becomes
a round trip that widens the race window, and the retry loops become retry
storms.

So each becomes **one store callback that the server performs inside one
transaction**:

| Today (client-side, several calls) | Store callback (one call, server decides) |
|---|---|
| `next_seq` + insert + retry on `seq` collision | `insert_run(attrs)` — server allocates `seq` |
| `next_iteration` + `insert_claim` + `taken?`/`seq_race?` | `claim_node(run_id, node_id)` → `{:ok, claim} \| :taken` |
| `label_for` sample count | computed by `insert_run` |
| Collector `next_seq` after restart | server allocates trace `seq`; client sends event ids |

This is worth doing in the Ecto store *first* (Phase 1), because the engine
becomes simpler and the in-process path gets the same guarantees the remote
path will.

### Decision C — A new package that the others depend on, not an optional Ecto

Two ways to get a runner without `ecto_sql`:

1. Make `ecto_sql` optional in `atelier` and guard the Repo-touching modules.
2. Move the run path into a new repository, `atelier_runner`, that `atelier`
   depends on.

**Recommend 2.** Option 1 is the `Code.ensure_loaded?` escape hatch
`docs/packaging-plans.md` already argued against, and a sprite would still
compile change requests, migrations and the transfer client to never call them.
The packages already split this way once and `Atelier.Test.Boundary` enforces
direction across repositories; a sixth repository is the established pattern.

Module names do **not** change. `Atelier.Engine` is still `Atelier.Engine`; it
just ships from `atelier_runner`. That is how the umbrella split was done and
it means no host code renames anything.

---

## 3. Package layout after the split

```
atelier_spec      values, wire format, ports              jason
     ▲
atelier_runner    run path + Store port + HTTP store       atelier_spec, ecto (schemas only), req, jason
     ▲
atelier           control plane + Ecto store               atelier_runner, ecto_sql, phoenix_pubsub, plug_crypto
     ▲
atelier_web       screens + runner REST API                atelier, phoenix, phoenix_live_view

atelier_langchain runtime adapter                          atelier_runner, langchain        ← was atelier
atelier_sagents   runtime adapter                          atelier_runner, atelier_langchain, sagents  ← was atelier
```

The adapter re-pointing is the part that makes the sprite possible: the sprite
needs `atelier_sagents`, and today `atelier_sagents` pulls in `atelier`, which
pulls in `ecto_sql`. Everything the adapters name from `atelier` is on the run
path already — `Traces.Capture`, `Traces.Redactor`, `Traces.Payload`,
`Correlation`, `Correlation.Ambient`, `Request`, `Observability`,
`Middleware.Modules`, `Tools`, `Tools.Modules`, `Tools.Spec`, `Config`,
`Runs.captured_definition/2` — so all of it moves into `atelier_runner` and the
adapters' imports do not change.

### What moves into `atelier_runner`

- `Atelier.Engine`, `.Node`, `.State`, `.Driver`, `.Host`
- `Atelier.Resolver`, `Atelier.CacheInvalidator` (reworked, §5)
- `Atelier.Runs` — **the execution half only**: `run/4`, `batch/3`, `refuse/3`,
  `spend_refusal/0`, `captured_definition/2`, dispatch and recording. The
  reading and reviewing half (`list`, `compare`, `review`, `siblings`) stays in
  `atelier` as `Atelier.Runs` queries — see the naming note below.
- `Atelier.Request`, `Atelier.Runtime`, `Atelier.Observability`
- `Atelier.Compositions.Topology`, `.Condition`, `Atelier.Patterns.*` runtime parts
- `Atelier.Traces.Capture`, `.Collector`, `.Redactor`, `.Payload`
- `Atelier.Correlation`, `.Field`, `.Ambient`, `.Links`
- `Atelier.Tools.Modules`, `.Registry`, `.Spec`, `Atelier.Tool`;
  `Atelier.Middleware.Modules`, `.Registry`; `Atelier.Context.Registry`; `Atelier.Files`
- The run-path half of `Atelier.Config` (runtime, registries, providers, spend,
  observability defaults, budget cap, **store**)
- Suite execution: `Atelier.Tests.Runner`, `.Assertion`, `.Budget`, the
  playback half of `.Cassette` (`playable?/1`, `stale?/2`, `play/1`),
  `Atelier.Tools.Invocation`, and `mix atelier.test`
- Schemas the run path pattern-matches on: `Run`, `Fixture`,
  `CompositionVersion`, `Trace`, `TraceEvent`, `ToolContract`, `TestCase`,
  `TestRun`, `TestResult`
- New: `Atelier.Store` (behaviour), `Atelier.Store.HTTP`, `Atelier.Runner`
  (facade, §4.5), `Atelier.Test.StoreConformance`

**Schemas need `ecto`, not `ecto_sql`.** `use Ecto.Schema` and changesets are in
`ecto`, which opens no connections and needs no adapter. Keeping the structs
means `%Run{}` matches keep working on both sides, and the HTTP store casts JSON
responses through the same changesets the Ecto store validates with. The
alternative — plain structs in the runner, Ecto schemas in `atelier`, mapped at
the boundary — doubles every schema for no gain.

**Naming note on `Atelier.Runs` and `Atelier.Config`.** Two packages cannot both
define the same module. Where a module splits, one half has to take a new name.
The plan was for the runner to keep the original name; what was built does the
reverse, which keeps every caller unchanged (see "As built").

---

## 4. The store port and the API

### 4.1 `Atelier.Store`

```elixir
defmodule Atelier.Store do
  # Definitions
  @callback live_definition(agent_key) :: {:ok, Definition.t(), etag} | {:error, :not_found | term}
  @callback version_definition(agent_key, version :: pos_integer) :: {:ok, Definition.t()} | {:error, term}
  @callback node_definition(composition_key, agent_key) :: {:ok, Definition.t()} | {:error, term}

  # Compositions
  @callback active_composition_version(composition_key) :: {:ok, CompositionVersion.t()} | {:error, term}
  @callback composition_version(id) :: {:ok, CompositionVersion.t()} | {:error, term}

  # Runs
  @callback get_run(id) :: {:ok, Run.t()} | {:error, :not_found}
  @callback insert_run(attrs) :: {:ok, Run.t()} | {:error, term}            # server allocates seq + label; idempotent on attrs.id
  @callback update_run(Run.t(), attrs) :: {:ok, Run.t()} | {:error, :stale | term}
  @callback claim_node(run_id, node_id, attrs) :: {:ok, Run.t()} | :taken | {:error, term}
  @callback child_runs(run_id, filters) :: {:ok, [Run.t()]}

  # Inputs and catalog
  @callback get_fixture(id) :: {:ok, Fixture.t()} | {:error, :not_found}
  @callback tool_contracts([name]) :: {:ok, [ToolContract.t()]}

  # Traces
  @callback write_events([event]) :: {:ok, accepted :: non_neg_integer} | {:error, term}
  @callback record_drops(trace_id, count) :: :ok

  # Switches
  @callback observability_settings() :: {:ok, map, etag}

  # Files tools wrote
  @callback put_file(run_id, path, content :: iodata, meta) :: {:ok, file_ref} | {:error, term}

  # Suites
  @callback suite_subjects() :: {:ok, [Subject.t()]}
  @callback suite_manifest(Subject.t(), opts) :: {:ok, manifest} | {:error, term}
  @callback record_test_run(attrs, results :: [map]) :: {:ok, TestRun.t()} | {:error, term}
end
```

Every callback returns a tagged tuple. The current code raises in places (the
resolver's `explain/2`, `{:ok, _} = save(...)` in the engine); over HTTP those
become network errors, and the engine's handling of them is part of Phase 4.

### 4.2 The REST API

Mounted by the host in its router next to the builder, from `atelier_web`:

```elixir
scope "/atelier" do
  pipe_through :api
  atelier_runner_api "/api/runner"     # new macro in Atelier.Router
end
```

Implemented as a `Plug.Router` (`Atelier.Web.RunnerAPI`), not LiveView, and
not dependent on the host's `:browser` pipeline. Versioned in the path: `/v1`.

| Method & path | Store callback | Notes |
|---|---|---|
| `GET /v1/agents/:key/definition` | `live_definition` | `ETag` = content hash; honours `If-None-Match` → 304 |
| `GET /v1/agents/:key/versions/:n` | `version_definition` | immutable — `Cache-Control: immutable` |
| `GET /v1/compositions/:key/nodes/:agent_key/definition` | `node_definition` | |
| `GET /v1/compositions/:key/active` | `active_composition_version` | `ETag` |
| `GET /v1/composition_versions/:id` | `composition_version` | immutable once published |
| `POST /v1/runs` / `PUT /v1/runs/:id` | `insert_run` | `PUT` with client id is idempotent: a retried insert returns the existing row |
| `GET /v1/runs/:id` | `get_run` | `ETag` = `lock_version` |
| `PATCH /v1/runs/:id` | `update_run` | requires `If-Match`; 412 on stale |
| `POST /v1/runs/:id/claims` | `claim_node` | 201 with the claim, 409 when taken |
| `GET /v1/runs/:id/children` | `child_runs` | filters: `status`, `node_id` |
| `GET /v1/fixtures/:id` | `get_fixture` | |
| `GET /v1/tools/contracts?names=` | `tool_contracts` | |
| `POST /v1/traces/events` | `write_events` | batch; idempotent on event id; server broadcasts to live screens |
| `POST /v1/traces/:id/drops` | `record_drops` | |
| `GET /v1/observability/settings` | `observability_settings` | `ETag` |
| `PUT /v1/runs/:id/files/*path` | `put_file` | raw body, `Content-Type` kept; idempotent on `(run, path, sha256)`; size limit configurable |
| `GET /v1/suites` | `suite_subjects` | every subject with at least one case |
| `GET /v1/suites/:kind/:key` | `suite_manifest` | the cases, their fixtures, the definition or composition version to run against, and the suite revision id (minted here if missing); `?case_ids=` for a selection |
| `POST /v1/test_runs` | `record_test_run` | test run + results in one transaction; idempotent on the client-chosen test run id; triggers the quarantine sweep server-side |
| `GET /v1/describe` | — | API version, server Atelier version, wire format version; the runner checks it at boot |

**Wire format.** JSON. Definitions through `Definition.to_map/1` /
`from_map/1` (already the transfer format). Runs and events through
`Atelier.Export`, so the encoding is deterministic and matches bundles. Errors
are `{"error": {"code": "...", "message": "..."}}` with codes the HTTP store maps
back onto the store's error atoms.

### 4.3 Concurrency on `runs.execution`

The composition run's `execution` map (state, completed, skipped, iterations,
log) is written read-modify-write by `Engine.save/2`. In one BEAM with one
driver this works. With two sprites driving the same run, or one sprite retrying
a request whose response was lost, the second write silently discards the
first.

Add **optimistic locking**: a `lock_version` column on `atelier_runs`
(`Ecto.Changeset.optimistic_lock/2`), surfaced as the run's `ETag`.
`update_run` with a stale version returns `{:error, :stale}` (HTTP 412), and the
engine reloads, re-applies its change to the fresh execution, and tries again.
This lands in Phase 1 against the Ecto store, because the same race exists today
for any host with two drivers, and the fix should not be HTTP-specific.

**Several drivers on one run is supported**, not merely survived. Any sprite can
pick up a run another sprite started — after a pause, a crash, or as a second
worker on a fan-out — by reading it and calling `drive/2`. The guarantees that
make that true, and that the conformance suite (§8, Phase 5) has to prove:

- a node is executed by at most one driver per iteration (the claim);
- no completed node's output is lost to a concurrent save (the lock);
- a driver that loses a stale-update race re-applies its change rather than
  failing the node;
- a run whose gate is approved while two drivers are waiting advances once.

The node claim does not need this: its unique index on
`(parent_run_id, node_id, iteration)` is already the concurrency control, and
`claim_node` runs it on the server.

### 4.4 Authentication

- **Fail closed**, the way transfer does: the API answers 404 to everything
  unless `config :atelier, runner_keys:` is non-empty.
- **Bearer key**, compared with `Plug.Crypto.secure_compare/2`, as
  `Environments.valid_inbound_key?/1` already does.
- **Separate from `transfer_key`.** A transfer key can land drafts; a runner key
  can write runs and traces. Neither should imply the other.
- **Named static keys**, so a key can be rotated without downtime and each
  sprite pool can have its own:

  ```elixir
  config :atelier, runner_keys: [
    build_pool: System.fetch_env!("ATELIER_RUNNER_KEY_BUILD"),
    build_pool_next: System.fetch_env!("ATELIER_RUNNER_KEY_BUILD_NEXT")  # during rotation
  ]
  ```

  The name of the key that authenticated a request is recorded on what it writes
  (`runs.runner`, `test_runs.runner`, stored files), so a record says where it
  was executed. Rotation is: add the new key, redeploy sprites with it, remove the
  old one. Keys are compared with `secure_compare` against every configured key,
  so lookup time does not reveal which name matched.
- **What a runner key cannot do**: anything outside §4.2. No drafts, no publish,
  no change requests, no authoring cases or fixtures, no cassette approval, no
  reading other agents' traces. It is a write path for results and a read path
  for what to run.
- **Actors.** Integration-mode refusals check `Actor.can?(actor, :execute)`. The
  actor is supplied by the host's code in the sprite; the API records the
  runner key's name alongside it rather than trusting a client-supplied actor id
  as an authenticated identity.

**Transport is the host's choice**, and the runner assumes nothing about it:
`base_url` may be a Fly private address (6PN `*.internal`, or Flycast) or the
main app's public HTTPS hostname. The key is required either way. Two
consequences for the code:

- The HTTP store accepts plain `http://` only for hosts ending in `.internal` or
  `.flycast`, or when `allow_insecure: true` is set explicitly. A key sent over
  plain HTTP on the public internet is refused at boot, not at the first request.
- The server side has no network allow-list of its own. A host serving the API
  publicly but wanting it reachable only privately mounts it behind its own plug
  or a separate Fly service; the deployment doc (Phase 6) shows both.

### 4.5 A facade for the runner

Hosts call `Atelier.run/1`, `Atelier.start_composition/…`, and implement
`Atelier.Engine.Driver`. `Atelier` (the facade) lives in `atelier`, which the
sprite does not have. So `atelier_runner` ships **`Atelier.Runner`**: the subset
of the facade that runs things — resolve, run, start, drive, advance, approve,
retry, rewind, get a run. `Atelier` delegates those functions to
`Atelier.Runner`, so existing host code is unchanged and sprite code calls
`Atelier.Runner` directly.

---

## 5. What replaces PubSub in the sprite

The sprite is not in the main app's cluster, so three things that ride on
`Phoenix.PubSub` today need another mechanism.

| Today | In the sprite |
|---|---|
| Publish broadcasts `{:atelier_invalidate, key}`; `CacheInvalidator` drops the cache entry | Cache entries carry the definition's `ETag` and an expiry (`config :atelier_runner, definition_ttl: :timer.seconds(30)`). On expiry, a conditional `GET` — usually a 304 and no body. |
| `Observability.set/2` broadcasts switch changes | Polled on the same TTL with `If-None-Match`. |
| Collector broadcasts written events to the live trace screens | The **server** broadcasts, from the ingest endpoint, after the write. Live screens keep working with no change. |

`CacheInvalidator` becomes conditional on the store: with a PubSub configured
(main app) it subscribes as now; with none (sprite) it is replaced by the TTL
check inside `Resolver.cached/1`.

**Settled: up to ~30 seconds of staleness after a publish is acceptable.** The
default TTL is 30 s and is configurable. There is no event stream: sprites pause
and resume, and a resumed sprite with a conditional `GET` is correct
immediately, while a stream has to notice it is dead and reconnect.

Two things keep the staleness from mattering inside a run:

- **A composition run pins what it resolved.** Each node's agent version is
  already pinned by the composition version, so a publish mid-run does not change
  a running composition — the TTL only affects which version the *next* run
  starts with.
- **A suite run resolves once**, from the manifest, so every case in one test
  run is checked against the same definition.

**The resolver's fallback still holds.** A failed `GET` is treated exactly like
a failed database read today: serve the last-known definition, then the code
baseline. A sprite that loses the main app keeps answering with what it last
knew — the property `Resolver`'s moduledoc already promises.

---

## 6. The trace collector over HTTP

`Traces.Collector` stays the single writer and keeps its batching, high-water
mark and drop counting; its sink changes from `Traces.write_batch/1` to
`Store.write_events/1`.

- **Event ids are generated in the sprite** and the server inserts with
  `on_conflict: :nothing`, so a batch retried after a timeout cannot duplicate.
- **`seq` is allocated by the server** per trace, removing the Collector's
  `next_seq` lookup after a restart.
- **Retry with backoff**, bounded by the existing `collector_high_water`. Past it,
  the Collector sheds and reports drops as it does now.
- **Flush on terminate** is kept, and matters more: a sprite that is stopped
  sends its last batch on the way down.
- A batch is accepted or rejected whole by the server per trace, the same
  per-trace isolation `Collector` added after one bad trace took down forty
  healthy ones.

---

## 7. What the host has to put in the sprite

`atelier_runner` runs the engine; the *host's* code still has to come with it.
Worth stating plainly so it is not discovered in production:

- **Tool implementations** (`config :atelier_runner, tools: [...]`) — this is the
  point of the sprite: a tool that writes Terraform writes it to the sprite's
  disk.
- **`Engine.Host` and `Engine.Driver` implementations.** If the host's callbacks
  read the host's own tables (`MyApp.Builds.get!/1` in the Driver example), they
  need the host's own API in the sprite. Atelier cannot proxy the host's schema.
- **`Context.Registry`, `Correlation.Links`, `Files`** — whatever the host
  configured, compiled into the sprite build.
- **Provider credentials** — the sprite calls the model provider directly.

### Files written by tools: an upload endpoint and a blob port

`Atelier.Files.open/2` reads back a file an agent wrote, for the builder's
screens. The main app cannot see the sprite's disk, so the sprite uploads them.

**In the sprite.** After a tool call, `Atelier.Files.written/3` already says
which paths the tool wrote. When the store is remote, the runner reads each file
and calls `Store.put_file/4` (`PUT /v1/runs/:id/files/*path`). Uploads go
through the same background queue as trace batches, so a slow upload never
blocks the agent; the trace event records the path, size and sha256, and the
upload's completion or failure is itself a trace event.

**In the main app.** A new port, **`Atelier.Blobs`**, stores the bytes:

```elixir
@callback put(key :: String.t(), content :: iodata, meta :: map) :: {:ok, ref} | {:error, term}
@callback get(ref) :: {:ok, iodata} | {:error, :not_found | term}
@callback delete(ref) :: :ok
```

- `Atelier.Blobs.Database` is the default: a new `atelier_files` table (run id,
  path, sha256, size, content type, `runner`, bytes). Fine for Terraform-sized
  files; a host whose tools write large artefacts should not use it.
- A host plugs in object storage (S3, Fly's Tigris) by implementing the
  behaviour and setting `config :atelier, blobs: MyApp.TigrisBlobs`. Atelier
  ships no S3 client; the `config :atelier, files:` port is the precedent.
- `Atelier.Files.open/2` checks the blob store first, then the local
  filesystem, so an in-process host is unchanged.
- Retention follows trace retention: pruning traces prunes their files.
- The API enforces `max_file_bytes` (default 10 MB) and the sprite skips —
  and records that it skipped — a file over it rather than failing the run.
- The redactor does not run over file bytes. A tool that writes secrets to disk
  is the host's problem, and pretending to scrub arbitrary files would be worse
  than saying so.

---

## 8. Phases

Each phase leaves every repository green and shippable. Phases 1–2 change no
behaviour a host can see.

### Phase 1 — The store port, inside `atelier`

1. Write the tripwire test from §1: run the agent and composition cases with a
   Repo that raises, and fill in any missing rows of the table.
2. Define `Atelier.Store` and `Atelier.Store.Ecto`. Add `config :atelier, store:`
   defaulting to `Atelier.Store.Ecto`.
3. Move each §1 database call behind a store callback. Start with the read path
   (resolver, compositions, fixtures, contracts), then runs, then the engine, then
   traces.
4. Collapse the client-side races into server operations (Decision B):
   `insert_run` allocates seq and label, `claim_node` replaces
   `next_iteration`/`insert_claim`/the `seq` retry, trace seq server-side.
5. Migration (`V2`): `lock_version` on `atelier_runs`; `runner` on
   `atelier_runs` and `atelier_test_runs`; client-supplied ids on trace events;
   the `atelier_files` table. Engine handles `{:error, :stale}` by
   reload-and-reapply.
6. Suite runs through the store: `Tests.Runner` reads one manifest
   (`suite_manifest`) instead of `Tests.list` + `current_revision` +
   `Fixtures.get` per case, and writes once (`record_test_run`) instead of a
   `TestRun` insert plus a `store_result` per case. The quarantine sweep moves
   to run after `record_test_run`.
7. `Atelier.Blobs` behaviour and `Atelier.Blobs.Database`; `Files.open/2` reads
   through it.
8. Credo-style check (or a boundary test) that no module on the run-path list
   calls `Config.repo!/0`.

*Done when:* the full suite passes, and the tripwire test passes with only the
store doing database work.

### Phase 2 — Extract `atelier_runner`

1. New repository `atelier_runner`, same `sibling/2` dependency scheme
   (`ATELIER_DEPS=path|hex|git`).
2. Move the §3 module list. Split `Atelier.Runs`, `Atelier.Config` and
   `Atelier.Tests.Cassette` (playback moves, record/approve stay) per the naming
   note. Add `Atelier.Runner` facade; `Atelier` delegates.
3. `mix atelier.test` moves to `atelier_runner` and runs from manifests, so it
   works the same in the main app and in a sprite. `--refresh` (which pulls from
   another environment) stays an `atelier`-only option.
4. `atelier` depends on `atelier_runner`; `Atelier.Store.Ecto` stays in `atelier`.
5. Re-point `atelier_langchain` and `atelier_sagents` at `atelier_runner`.
6. Extend `Atelier.Test.Boundary` (it ships from `atelier`; it needs to ship
   from `atelier_runner` now, as the lowest package with a boundary): the runner
   may not name `Ecto.Repo`, `Ecto.Query`, `Ecto.Multi`, `Phoenix.PubSub`, or any
   `atelier` module.
7. `mix hex.build` with `ATELIER_DEPS=hex` across all six, per the existing
   release check.

*Done when:* `atelier_runner` compiles and its own tests pass with no
`ecto_sql` in its lockfile, and every other repository's suite is unchanged.

### Phase 3 — The runner API in `atelier_web`

1. `Atelier.Web.RunnerAPI` (`Plug.Router`), the `atelier_runner_api` macro.
2. Auth plug: named `runner_keys`, fail closed, key name assigned to the conn
   and stamped on everything the request writes.
3. One handler per §4.2 row, each `decode → Store.Ecto → encode`.
4. `ETag` / `If-None-Match` / `If-Match` handling; 304, 409, 412.
5. Ingest broadcast for traces; quarantine sweep after `POST /test_runs`.
6. File upload: streaming body read with `max_file_bytes`, into `Atelier.Blobs`.
7. Request tests per endpoint, including auth refusals, rotation (two keys live
   at once) and idempotent retries.

*Done when:* every endpoint is covered, and `curl` against the example host
can resolve a definition and record a run.

### Phase 4 — `Atelier.Store.HTTP`

1. `Req`-based client, configured with `base_url`, `key`, timeouts, retry
   policy (retry idempotent requests and `PUT`/`PATCH` with `If-Match`; never
   blindly retry a `POST` without an idempotency key).
2. Error mapping back to store atoms; `{:error, :unavailable}` for network
   failures so the resolver falls back and the engine can park a run.
3. TTL cache with conditional `GET` (§5); observability polling.
4. Collector sink swap (§6); file uploads on the same background queue (§7).
5. Boot checks: `GET /v1/describe`, refuse to start on an incompatible API
   version; refuse a plain-`http` `base_url` that is not private (§4.4).
6. Telemetry events for every call (`[:atelier_runner, :store, :request]`) so a
   host can see latency to the main app.

*Done when:* the conformance suite (Phase 5) passes against it.

### Phase 5 — Conformance and the end-to-end example

1. `Atelier.Test.StoreConformance`, shipped from `atelier_runner`, in the style
   of `Atelier.Test.RuntimeConformance`: every callback's contract, the claim
   race, the stale update, idempotent inserts, event dedup, file upload dedup,
   and the multi-driver guarantees in §4.3 (two drivers on one fan-out, two
   drivers waiting on one gate).
2. Run it against `Store.Ecto` in `atelier`, and against `Store.HTTP` in
   `atelier_web` (HTTP store → in-process Bandit server → `RunnerAPI` →
   `Store.Ecto` → test database).
3. Run the existing engine tests (router, graph, parallel judge, repair,
   rewind, gates) a second time over the HTTP store. Any difference is a bug in
   one of the two.
4. Run the existing suite-runner tests (`test_suites_test.exs`,
   `test_kit_test.exs`, `ci_test.exs`) over the HTTP store too, and
   `mix atelier.test` from a process with no Repo configured.
5. `atelier_examples/hello_runner`: a second Mix app with only
   `atelier_runner` + `atelier_sagents`, no database, pointed at `hello_agent`.
   Drives the `story` composition remotely, runs its suite with
   `mix atelier.test`, and writes a file the builder then shows.
6. Fault tests: main app unavailable mid-run (resolver falls back, run parks),
   lost response on a claim (retry gets 409, engine moves on correctly), sprite
   killed mid-batch (no duplicate events on restart).

### Phase 6 — Fly sprite deployment and docs

1. `docs/remote-runner.md`: the configuration in "The problem", key rotation,
   what the host must ship (§7), and failure behaviour.
2. A Fly section covering both transports: the main app over 6PN/Flycast, and
   over its public hostname (with how to keep the API off the public service if
   wanted); secrets for the runner keys and provider keys; key rotation; sprite
   pause/resume and why the TTL cache is correct across it; plugging Tigris in
   as the `Atelier.Blobs` implementation.
3. CHANGELOG entries in all six repositories; onboarding's package table gains
   `atelier_runner`.

---

## 9. Risks and open questions

- **Latency.** A composition node today makes ~8–10 database round trips
  (claim, reloads, saves, run insert/close, child reads). At 20–50 ms each over
  the network that is noticeable but small next to a model call. Decision B
  removes several; if it matters, add a coarser `complete_node` callback that
  does `apply_result`'s save-claim-and-run in one request.
- **Engine code that assumes `{:ok, _} = save(...)`.** Pattern-match crashes are
  fine against a local database and wrong against a network. Phase 4 has to
  audit every bare match in `Engine` and decide: retry, park, or fail the node.
- **The assistant** runs agents too (`Atelier.Assistant`). It stays in the main
  app on the Ecto store; nothing here moves it to a sprite.
- **Multi-driver edge cases.** Supporting several drivers per run means the
  engine's handling of a lost race has to be right everywhere, not just in
  `save/2`. `approve/3`, `retry/1` and `rewind/3` all write the run; each needs
  a stale-update test, and Phase 1 is the place to find out whether any of them
  cannot simply be re-applied.
- **Suite-run size.** A `POST /test_runs` for a large suite carries every result
  and its assertion detail in one body. If that outgrows the body limit, split it
  into create-then-append with the transaction moved to a final "close" call;
  start with the single request.
- **Database blob default.** Easy to start with and easy to outgrow. The
  deployment doc should say plainly that a host whose tools write anything
  large should configure object storage before going to production.
- **Payload size.** Traces can be large (full prompts and responses). Gzip
  request bodies from the runner, and set a server-side body limit the
  collector's batch size respects.
- **Version skew.** Runner and main app can be deployed at different times.
  `GET /v1/describe` and the wire format version make skew a refusal at boot
  rather than a confusing failure mid-run; the API keeps `/v1` stable and adds
  `/v2` for breaking changes.

# Changelog

## Unreleased

The first version. Not published yet: the definition format becomes a public API
the moment it is, and it should survive real use here before anyone else builds
on it.

### Since the last note

- **SQLite.** A host whose Repo uses `ecto_sqlite3` runs all of Atelier. What
  differed from Postgres — raw SQL in the bundle writer and migrations,
  `DISTINCT ON`, the claim's row lock, prefixes — goes through
  `Atelier.Dialect`, chosen from the Repo's adapter, so there is nothing to
  configure. On SQLite, Atelier refuses to start without
  `default_transaction_mode: :immediate` or below SQLite 3.35. It promises one
  driver per composition run there. Pruning traces vacuums incrementally. See
  `docs/sqlite.md`. Both test suites run on both databases in CI.
  `auto_vacuum` is set by `after_connect: {Atelier, :sqlite_after_connect, []}`,
  no longer by `custom_pragmas`, which wrote on every connection and made
  another transaction's next write fail with "Database busy" now and then.
- **Schema v26.** Run `Atelier.migrate(to: 26)`. The applied version is recorded
  in an `atelier_schema` table on every database, no longer as a Postgres table
  comment. A database still on v25 is read the old way until it migrates; that
  fallback goes with the first Hex release, so migrate to v26 before upgrading
  past it.

- **Runs stream what their agents do, as they do it.** `stream:` on
  `Atelier.run/4`, compositions and `build_agent/2` sends deltas, tool calls
  and results, whole messages and composition node changes to
  `Atelier.Stream.subscribe/1` — on the host's PubSub, from the host itself or
  from a runner in a sandbox (over `Atelier.Web.RunnerSocket` with
  `slipstream`, or the runner API). `Atelier.Stream.Event` is the format;
  `Atelier.Runtime` gains `:on_event` and `capabilities().streaming`, which
  both adapters implement. The builder's trace screen, composition-run screen
  and run dialog show a live run as it goes, and the assistant streams through
  the same path. See `docs/remote-runner.md`.

- **Agents can run where the database is not.** The run path — resolver,
  engine, recording runs, suites, capture — moved to a new package,
  `atelier_runner`, under the same module names, and reads and writes through
  `Atelier.Store`. In-process that is `Atelier.Store.Ecto`, the default, and
  nothing changes for a host. In a sandbox it is `Atelier.Store.HTTP`, calling
  the runner API that `atelier_web` serves (`atelier_runner_api/1`), keyed by
  `config :atelier, runner_keys:`, or by tokens the host issues itself and
  checks with an `Atelier.RunnerKeys.Verifier` (`runner_key_verifier:`), such
  as one that expires with a single sandboxed run. See `docs/remote-runner.md`.
- **Schema v25.** Run `Atelier.migrate(to: 25)`: `lock_version` and `runner`
  on runs, `runner` on test runs, and tables for files a runner uploads
  (`Atelier.Blobs`, kept in the database by default). Versions 2 to 24 still
  mean v1.
- **Two drivers on one composition run cannot run one node twice.** A claim is
  decided under the run's row lock, and a node whose answer is recorded but not
  yet merged reads as taken. Before, a second driver could take a node another
  had just finished and run it again; `Atelier.Test.StoreConformance` found
  both ways it could happen.
- **A stale write to a run is refused, not lost.** The engine's writes carry
  `lock_version`. A driver that loses a race reads the run again and re-applies
  its change.
- **A suite reads once and records once.** `Atelier.Tests.Runner` takes its
  cases, fixtures and revision in one manifest, and writes the test run and every
  result in one transaction.
- **Trace batches are idempotent on `(trace_id, seq)`**, so a batch retried
  after a lost answer cannot double a trace's counts.
- **Seeding middleware contracts** is `Atelier.Middleware.seed/0`, behind the
  same `Atelier.seed_middleware_contracts/0`.
- **The examples have their own repository.** `examples/hello_agent` moved,
  with its history, to `atelier_examples`, and became projects there:
  `hello_agent` for one agent and its tool, `story_by_hand` and
  `story_driver` for a composition run by the host's loop and by the driver,
  and `hello_runner` for the agent run from a project with no database.
  Each takes the packages through `ATELIER_DEPS` like the other repositories.
- **Writes to the test library need an actor.** `Atelier.upsert_tool/2`, every
  fixture and case write, and `Atelier.review/3` take an `Atelier.Actor` and
  refuse `{:error, :forbidden}` without `:draft`. They took none before, so a
  viewer who reached the screen could author the cases that decide whether a
  change may publish. Writes with nobody behind them — the quarantine sweep —
  go through the new `Atelier.Actor.system/0`.
- **Publishing is one transaction**, as are draft discard, archive, opening and
  approving a change request, and a bundle import. A publish that failed part way
  could leave a version marked `published` that nothing routed to.
- **Capture stopped losing data.** The Collector's `seq` counters are a bounded
  cache over what is stored, so a restart continues a live trace instead of
  colliding with it and discarding the batch; a batch that cannot be written is
  retried an event at a time. The Redactor matches `x-api-key`,
  `client_secret`, `cookie` and `*_api_key`, which all got through before.
- **The engine repairs, rewinds and retries.** A node with `repair: %{max: n}`
  is handed the reason its verification failed and goes again; `from:` sends an
  earlier node back instead, through the new `Atelier.Engine.rewind/3`.
  `Atelier.Engine.drive/2` carries on a run that already exists, which is what
  a retry needs. `Engine.retry/1` now works at all.
- **`Atelier.Engine.Host` is actually called.** `:started`, `:completed`,
  `:failed`, `:gated` and `:repairing` all reach a host, with the node's own run
  and its output.
- **A host's `build_opts/2` cannot redirect where a run is recorded.** The
  option naming which row to write into is `:into`; it was `:run_id`, which is a
  correlation field in more than one host's config.
- **`mix agents.{pull,push,test}` and `Atelier.Tests.ExUnit` are gone**, and
  `mix atelier.test --refresh` no longer calls a deprecated task.
- **A migration target the squash folded into v1 is answered rather than
  refused.** A host with one migration per version could not build a fresh
  database at all.
- **The test kit's broken helpers work.** `force_publish/2` publishes,
  `approve_and_publish/2` invalidates the cache it should, `fixture/2` resolves
  the agent key it is given, and the three run assertions read the interactions
  where they actually are. `seed_tools/0`, `seed_middleware/0`, `run_case/2`,
  `run_suite/3` and `fixture_from/2` are gone: nothing called them and each was
  a line over a public function.
- **CI runs `mix precommit` for every package**, and `precommit` checks
  formatting rather than rewriting it.

- **Five repositories, one per package.** The umbrella is gone. An umbrella
  child that depends on a sibling cannot be published — Hex drops the sibling
  under "Dependencies excluded from the package" and builds a tarball that fails
  at the consumer's first compile — so a library meant for release could not
  stay one. `atelier_spec`, `atelier`, `atelier_web`, `atelier_langchain` and
  `atelier_sagents` are now separate repositories with their own configs, locks,
  doc sets and boundary tests; each package's history came across intact.
- **The test kit ships.** `Atelier.Test.Seed`, `Atelier.Test.DataCase`,
  `Atelier.Test.Tree`, `Atelier.Test.FrameworkStub`, the stub tools and
  `Atelier.Test.Boundary` moved from `test/support` into `lib/atelier/test/`
  and are part of the package, so an adapter in another repository tests
  against this library's seed rather than a copy of it. The seed bundle ships
  with them, at `Atelier.Test.Seed.bundle_path/0`.
- **Sibling versions are one variable.** `ATELIER_DEPS=hex` for the version
  requirement Hex publishes, `ATELIER_DEPS=path` for a checkout beside this
  one, git otherwise.

- **The library's tests live here.** A repo, an endpoint and a seed under
  `test/support` stand in for a host, and the 557 tests that used to prove
  the library from inside its first host run in `mix precommit` in this
  repository.
- **`config :atelier, spend:`** is where a host says whether this node may
  call a provider for a builder run or an assistant turn. A host used to wrap
  the runtime in a behaviour of its own to say so.
- **The definition decides the model.** `fallback_models` on a definition are
  built and handed to the agent — they were stored and ignored — and a model
  spec's `"stream"` is honoured beside `"temperature"`.
- **`Atelier.chat_model/2`** builds a chat model from a spec and no agent, for
  a one-off provider call, so a host keeps no model constructor of its own.
- **`Atelier.Migration.update_definitions/2`** changes published definitions
  from a migration, the same way in every environment, as a version with
  origin `migration` and a changelog.
- **Middleware a definition names gets the agent's model** under both names
  the framework's middleware read, and a host's own capture entry runs first
  wherever it was handed over.
- **A middleware option may be `"{{name}}"`**, filled at build time from the
  agent's context by the same rules as the prompt. A placeholder the
  definition does not declare blocks publishing.

- **A host writes tools, not registries.** `Atelier.Tool` is the behaviour a
  tool implements, and `config :atelier, tools: [...]` is the registry. The
  shipped `Atelier.Tools.Modules` answers every question the library used to
  ask a host's `Atelier.Tools.Registry`, which is now something to implement
  only when a list of modules cannot describe your tools.
- **Middleware likewise.** The framework's middleware is registered by the
  library; a host adds its own under `config :atelier, middleware:`.
  `Atelier.seed_middleware_contracts/0` writes the catalog entries.
- **`Atelier.build_agent/2` takes a key.** It resolves the live definition —
  or with `chain:` the version a chain pins — fills the prompt from `context:`,
  and builds. A host no longer resolves, renders, and swaps the prompt itself.
  `Atelier.definition/2` takes `chain:` too.
- **An agent built by a host runs real tools.** `Atelier.Runtime.Sagents.build/2`
  defaults to `:integration`; `run/3` still names its mode. It used to default
  to `:stubbed`, so a host that forgot to pass its own functions got tools that
  answered "no stub".
- **A missing context value is logged** by the runtime, at `:error`, naming
  the agent and the variable, rather than by every host.
- **`examples/hello_agent`** — the smallest host: one agent, one tool, and the
  builder mounted at `/atelier`.
- **`Atelier.flush_traces/0`** writes buffered capture now, for a script or a
  Mix task that runs one agent and exits before the collector's timer fires.
- **A reasoning model's thinking is not its answer.** The runtime drops
  thinking parts when it turns a message into text, so a chain step is handed
  what the previous step said and not its notes to itself.
- **`examples/hello_agent` runs a chain too**, on its own page: an outline, a
  gate, a story.
- **…and the same chain through `Atelier.Chains.Driver`**, on a page beside it,
  so the two ways of driving a chain can be read side by side.

### What it does

- **Definitions in the database.** An agent's prompt, tools, model, output
  schema, and middleware become versioned data, resolved at construction with a
  three-step fallback — database, last-known, code baseline — so a database
  problem degrades rather than taking a conversation down.
- **A drafting and testing loop.** Open a draft from the live version, edit it,
  run it against saved inputs, compare runs, rate them. Runs never execute
  tools: a tool call comes back as data to display.
- **Tool contracts as data, implementations as code.** The catalog is editable
  and versioned; behaviour stays Elixir and is reviewed as code. Publishing is
  blocked while a definition names a tool nothing implements.
- **Chains versioned as a unit,** with each step pinned to an agent version, so
  "which combination did we ship" has an answer.
- **A regression library.** Cases belong to the agent rather than a version and
  keep running against every version after. Assertions are tiered by how
  deterministic they are; flapping cases are quarantined automatically.
- **Change requests as the only path to production.** An author cannot approve
  their own; approvals bind to the definition hash they approved. Rollback needs
  no approval. Break-glass is permanently recorded.
- **Transfer between environments,** in either direction, where the strongest
  thing a transfer can do is create a draft.
- **CI that costs nothing.** Cassettes replay recorded responses, so the
  deterministic assertions run with no provider call and no key.
- **One testing vocabulary for agents, tools, and chains.** A *fixture* is a
  saved input, a *test case* is a fixture plus what has to be true of the
  answer, a *run* is what happened. The same three screens serve all three
  subjects (`Atelier.Subject`); fixtures can be edited and deleted, cases are
  authored from a fixture and an expected output or promoted from a run, and
  a selection of cases runs as a partial suite that is never publish evidence.
  One run dialog opens from the testing screens, the draft editor (against the
  unsaved working copy, labelled as such), the agent page, and a version page.
- **A chain runner built for production.** `Atelier.Chains.Runner` runs a
  chain step by step with the hand-off, gate, verification, and repair rule the
  chain's step data declares; `advance/2` runs one step of a persisted chain
  run and returns, so a host's job worker and the builder's chain tests drive
  the same code. `Atelier.Chains.Host` is the sixth host behaviour — context,
  agent options, checks, and step events — and every callback is optional.
- **Tool runs are runs.** Exercising a tool records a run against its
  contract, so a tool's fixtures can be run and promoted the way an agent's can.
- **Traces are the library's.** `Atelier.Middleware.Observability` captures
  every turn, tool call, and state change into `atelier_traces` and
  `atelier_events`, with the correlation columns generated from the host's
  declaration and the agent key and version stamped on every trace. Switches
  (`capture`, `sample_rate`, `redact`, `retention_days`, allowlists) are
  runtime overrides broadcast cluster-wide. An agent's traces sit beside its
  fixtures, cases, and runs; a cross-agent index serves incidents; a captured
  turn becomes a fixture in one click, with what production answered
  recorded as a baseline run, and the draft editor opens on it. Two host behaviours:
  `Atelier.Correlation.Links` for where a value leads, and
  `Atelier.Correlation.Ambient` for what only the process knows.
- **An assistant on every screen.** Ask opens a chat with an agent that
  reads the page and edits it on the person's behalf — the working copy on
  the draft editor, the fixture and case forms, a new fixture or case, a
  prompt fix from a run, a fixture from a trace turn, a comment on a change
  request. Edits land unsaved where the person's would; it acts with the
  person's permissions and can never approve, publish, or delete. It is an
  Atelier agent itself, with a shipped baseline a host adopts, and a surface
  behaviour (`Atelier.Assistant.Surface`) a host implements for screens of
  its own.
- **A new agent can be authored** — blank, or as a copy of another — and
  starts as a draft, so its first publish goes through a change request like
  every later one.
- **`mix atelier.test` runs everything.** Agents' cases against their live
  definitions, tools' against their contracts, chains' through the runner;
  `--agent`, `--tool`, and `--chain` narrow it. Exported case files carry the
  subject, the class, the stubs, and the fixture inline.

### Fixed before release

- **The root layout did not load the LiveView client.** Pages rendered correctly
  and did nothing — every `phx-click` inert, no error anywhere. `LiveViewTest`
  drives the LiveView process directly and never loads a browser, so a full green
  suite proved nothing about it. The layout now emits a `phx-track-static` script
  tag with a digest-resolved path, matching what a generated Phoenix root layout
  does, and a test fetches the src to prove it is actually served — a tag
  pointing at the wrong path is exactly as inert as no tag.

### Known gaps

- **Sub-agent parentage is detected but not linked.** A delegate's trace is
  identified as delegated work; which trace delegated it needs a carrier Sagents
  does not currently offer that is not persisted agent state.
- **Semantic (LLM-judge) assertions are declared and not evaluated.** They report
  "did not run" rather than passing.
- **Correlation-aware routing is not on the hot path.** Scoped and percentage
  activations are recorded and resolvable; wiring them into agent construction is
  the next piece.

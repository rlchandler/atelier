# Atelier, module by module

A tour of the codebase for someone who just cloned it. Read the README first for
what the library *does*; this is the map of where that lives in the source.

## Where the code is

Six packages, one repository each. It was an umbrella; an umbrella child that
depends on a sibling cannot be published, so each stands alone and depends on the
others as an ordinary dependency.

| Repository | Holds | Depends on |
|---|---|---|
| [`atelier_spec`](https://github.com/rlchandler/atelier_spec) | What a definition *is*: the values, the patterns, the wire format, the ports. Pure functions. | `jason` |
| [`atelier_runner`](https://github.com/rlchandler/atelier_runner) | The run path, with no database: resolver, engine, recording runs, suites, capture, the registries — reading and writing through `Atelier.Store`, which is the host's database in-process or the runner API from a sandbox. | `atelier_spec`, `ecto`, `req` |
| [`atelier`](https://github.com/rlchandler/atelier) | The control plane, and the store over the host's database: persistence, versioning, review, publish, traces, bundles, migrations, `Atelier.Store.Ecto`, and the shipped test kit. | `atelier_spec`, `atelier_runner`, `ecto_sql`, `phoenix_pubsub` |
| [`atelier_web`](https://github.com/rlchandler/atelier_web) | The builder's screens, the assistant's surfaces, and the runner API. | `atelier`, `phoenix`, `phoenix_live_view` |
| [`atelier_langchain`](https://github.com/rlchandler/atelier_langchain) | The LangChain runtime adapter, and everything LangChain-shaped the Sagents one also needs: models, tools, messages, replay. | `atelier_runner`, `langchain` |
| [`atelier_sagents`](https://github.com/rlchandler/atelier_sagents) | The Sagents runtime adapter: an agent, its middleware, its state. | `atelier_runner`, `atelier_langchain`, `sagents` |

The dependencies only point one way, and the compiler enforces it: `atelier`
naming a module from `atelier_web` does not build. When the control plane needs
something framework-shaped it asks the configured runtime through
`Atelier.Runtime.optional/3`.

Module names did not change when the run path moved to `atelier_runner`:
`Atelier.Engine` is still `Atelier.Engine`, it just ships from there. Where a
module mixed the two concerns, the run-path half took a new name and the
original delegates to it — `Atelier.Runs.Execution`,
`Atelier.Tools.Implementations`, `Atelier.Middleware.Implementations`,
`Atelier.Tests.Playback`. `docs/remote-runner.md` is the guide to running
agents without the database.

Working on two at once means checking them out side by side and setting
`ATELIER_DEPS=path`, which turns each sibling into a path dependency. Without it
they resolve from git.

Paths below are relative to a repository's `lib/`, and say which repository when
it is not obvious. Modules marked **public** are in `Atelier.API`'s allow-list — a
host application may name them. Everything else is internal: readable,
documented, but not something a consumer should reference. A test enforces that,
and the package boundaries with it — each
repository runs `Atelier.Test.Boundary`, which ships from `atelier` so one rule
checks all five.

---

## 1. The shape of the thing

Atelier turns an agent's prompt, model, tools, and middleware into **versioned
rows in the host's database**, and gives you screens to edit, test, review, and
publish them without a deploy.

Four ideas carry most of the codebase:

| Idea | What it means |
|---|---|
| **Definition** | What an agent *is*, as data — prompt, model, tools, middleware, output schema, declared context variables. |
| **Version** | An immutable snapshot of a definition, with a content hash. Versions are never edited. |
| **Draft** | The one mutable version per agent. You edit the draft, then propose it. |
| **Change request** | The in-app pull request. The only path from draft to live. |

A request at runtime goes: agent key → `Resolver` → live `Version` → `Definition`
→ `Runtime` → provider. Everything else in the library exists to get the right
definition into that path, or to observe what happened after.

### Suggested reading order

1. `atelier/lib/atelier.ex` — the facade, and its moduledoc's "What you can do here" index.
2. `atelier_spec/lib/atelier/definition.ex` — the central value.
3. `atelier/lib/atelier/resolver.ex` — the read path, with its three-step fallback.
4. `atelier/lib/atelier/publish.ex` + `change_requests.ex` — the write path and its gate.
5. `atelier_langchain/lib/atelier/runtime/lang_chain.ex` — how a definition becomes a running chain.
6. `atelier_sagents/lib/atelier/runtime/sagents.ex` — the same, for an agent framework on top of it.
7. `atelier_spec/lib/atelier/ports.ex` — every behaviour a host or an adapter writes.
8. `atelier_examples/hello_agent/` — the smallest complete host, ~10 files. Then
   `story_by_hand/` and `story_driver/` beside it, for a composition.

---

## 2. Entry points

| Module | Role |
|---|---|
| `Atelier` **public** | The facade. ~250 functions, almost all `defdelegate`s to a context module. 1,300 lines, and the moduledoc is the index. |
| `Atelier.API` **public** | The public surface *as data*. One list drives `mix docs`'s filter, the boundary test, and its own moduledoc, so they cannot drift. |
| `Atelier.Config` | Everything the library takes from its host, resolved in one place: repo, pubsub, runtime, registries, providers, `spend`. Start here when something is "not configured". |
| `Atelier.Supervisor` | What the library runs: cache invalidator, trace collector, assistant task supervisor. Hosts add `Atelier` to their tree. |
| `Atelier.Router` **public** | The `atelier "/path"` macro that mounts the builder's screens in a host router. |

> **Note.** The facade is not the library's own call path — the web layer and
> tests call context modules directly. If you add a function to a context, adding
> the matching `defdelegate` is a separate, deliberate step.

---

## 3. Core domain

### Values you pass around

| Module | Role |
|---|---|
| `Atelier.Definition` **public** | The struct. `new/1`, `from_map/1`, `to_map/1`, and the canonical hash. |
| `Atelier.Definition.ContextVariable` **public** | One declared input to a prompt: name, type, required, default. |
| `Atelier.Definition.Diff` | Structural comparison of two definitions, for review screens. |
| `Atelier.Actor` **public** | Who is acting and what they may do. Five permissions. The host builds these; the library never authenticates. |
| `Atelier.Subject` **public** | What a fixture/case/run is *about*: an agent, a tool, or a composition. Normalises the three into one shape. |
| `Atelier.TextDiff` | Line-level text diff, used by the review screens. |

### Storage and lifecycle

| Module | Role |
|---|---|
| `Atelier.Definitions` | Reads and writes over agents and their versions. `create_agent`, `create_version`, `active_definition`, `versions`. |
| `Atelier.Drafts` | The editable copy. Open, update, discard, and the draft-holder bookkeeping ("who has this open"). |
| `Atelier.ChangeRequests` | The in-app PR: open, approve, request changes, withdraw, plus **`blockers/2`**, the seven-way publish gate. 700 lines; the biggest single context. |
| `Atelier.Publish` | Freezing a candidate and making it live. Also `rollback/4` and `break_glass/4`. |
| `Atelier.Activations` | What is live, for whom — percentage and scope rollouts. See the caveat in §12. |
| `Atelier.Resolver` | Agent key → definition, with a three-step fallback: database, last-known cache, code baseline. A database outage degrades rather than taking conversations down. |
| `Atelier.CacheInvalidator` | Applies invalidations broadcast by other nodes over PubSub. |
| `Atelier.Actors` | Turns the actor ids in the audit trail back into display names. |
| `Atelier.Context` / `.Registry` **public** | Whether a definition's declared context variables can actually be filled at its call site. A host implements the registry; publishing is refused if a prompt asks for something the call site cannot supply. |
| `Atelier.Providers` **public** | The provider table and credentials this node can reach. |

---

## 4. Execution

| Module | Role |
|---|---|
| `Atelier.Runtime` **public** | The behaviour: one seam, three modes (`:integration`, `:stubbed`, `:replay`). Implement only if you are not on Sagents. |
| `Atelier.Runtime.Sagents` **public** | The shipped adapter: builds and runs a `Sagents.Agent`. ~850 lines doing six jobs — replay, model construction, tool binding, middleware assembly, state seeding, result shaping. Optional dependency; the library compiles without it. |
| `Atelier.Request` | Definition + input → a provider request. Renders the prompt, resolves context variables, records what was sent. |
| `Atelier.Runs` | Executing a definition against a test input and keeping every result. Also the refusal rules: permissions, dangerous tools, and the `spend` switch. |
| `Atelier.Observability` | Runtime switches for trace capture, and the middleware entry that reads them. |

### Compositions

An arrangement of agents, versioned as one unit, each node pinned to an agent
version. A chain is the arrangement that is a line.

| Module | Role |
|---|---|
| `Atelier.Compositions` | The context: compositions, their versions, drafts, and node resolution. |
| `Atelier.Compositions.Topology` | Nodes and edges, and the three rules a legal arrangement obeys. |
| `Atelier.Patterns` | The registry of patterns, and validation through the one a composition names. |
| `Atelier.Patterns.Pattern` **public** | The behaviour a pattern implements: normalise, validate, diff, events. |
| `Atelier.Patterns.Chain` | The first pattern: agents in a line, and the editor operations that change one. |
| `Atelier.Patterns.Chain.Steps` | Editing a chain's step list, as pure functions. Easiest module in the stack to read. |
| `Atelier.Patterns.Graph` | Nodes and edges written out, and the editing every other pattern borrows. |
| `Atelier.Patterns.Router` | One agent decides; the run takes one branch and skips the rest. |
| `Atelier.Patterns.ParallelJudge` | Several answer at once; one judge reads them all. |
| `Atelier.Compositions.Condition` | Whether an edge is taken. Five forms, no expression language. |
| `Atelier.Engine` | Runs a composition: ready set, claim, execute, merge. One engine for every pattern. |
| `Atelier.Engine.Node` | Runs **one node**: resolve, build the input, execute, verify. |
| `Atelier.Engine.State` | The run's shared map, and the reads/writes rules about who may change it. |
| `Atelier.Engine.Driver` **public** | The loop **between** nodes, with the decisions left to the host (retry, park, give up). |
| `Atelier.Engine.Host` **public** | What a host adds to a run: per-node context, agent options, verification, node events. |

`docs/compositions.md` is the long-form guide and worth reading before touching
any of these.

---

### Where the database is

Everything above reads and writes through one behaviour, so it runs the same
next to the database and in a sandbox without one.

| Module | Role |
|---|---|
| `Atelier.Store` **public** | The behaviour: every read and write the run path makes, coarse enough that a race is decided on the side with the database. |
| `Atelier.Store.Ecto` **public** | The host's database. The default; what the runner API serves. |
| `Atelier.Store.HTTP` **public** | The runner API, from a sandbox. Retries only what is safe to repeat; revalidates what it caches. |
| `Atelier.Store.Wire` | The JSON both ends speak. |
| `Atelier.Runner` **public** | The run path's facade and child spec, for a sandbox that has no `Atelier`. |
| `Atelier.RunnerKeys` | Who may call the runner API, by name. |
| `Atelier.Blobs` **public** | Where files a runner uploads are kept; `Atelier.Blobs.Database` by default. |
| `Atelier.Stream` **public** | What an agent is doing, as it does it: `emit`, `subscribe`, and where events go (PubSub here, `Atelier.Stream.Remote` from a sandbox). |
| `Atelier.Stream.Event` **public** | The stream format, in `atelier_spec` beside the trace format. |

`Atelier.Test.StoreConformance` holds both stores to the same answers, including
two drivers on one run; `test/atelier/store_tripwire_test.exs` fails if anything
on the run path reaches for the Repo directly.

---

## 5. Tools and middleware

The governing idea: **a contract is data, an implementation is code.** The
catalog is editable and versioned in the database; behaviour stays in Elixir and
is reviewed as code. Publishing is blocked while a definition names a tool
nothing implements.

| Module | Role |
|---|---|
| `Atelier.Tool` **public** | The behaviour a tool module implements. This is the one you write. |
| `Atelier.Tools` | The catalog: contracts, versions, and whether anything implements each one. |
| `Atelier.Tools.Modules` | The default registry, reading `config :atelier, tools: [...]`. |
| `Atelier.Tools.Registry` **public** | The behaviour to implement only if a list of modules cannot describe your tools. |
| `Atelier.Tools.Variable` / `.Output` | One argument a tool takes; what it gives back. |
| `Atelier.Tools.Fulfilment` | Whether the Elixir behind a tool matches what its contract claims. |
| `Atelier.Tools.Invocation` | Exercising one tool alone — no agent, no model, no prompt. |
| `Atelier.Tools.Scaffold` | Generates the Elixir a contract is waiting for. |
| `Atelier.Middleware` | The middleware an agent runs, as data. |
| `Atelier.Middleware.Modules` | The registry: what the framework ships plus what the host adds. |
| `Atelier.Middleware.Registry` **public** | The host-implemented alternative. |
| `Atelier.Runtime.Sagents.Observability` **public** | The shipped capture middleware. Added to **every** agent the runtime builds, named or not. |

A middleware option may be `"{{name}}"`, filled at build time from the same
context the prompt is rendered from. An undeclared placeholder blocks publishing.

---

## 6. Testing — two different things with confusingly similar names

This trips up everyone once. Read this table before you grep.

| Namespace | What it is |
|---|---|
| `Atelier.Tests.*` | **The product.** The regression library that lives in the database: cases, suites, cassettes, quarantine. Users interact with it through the builder's screens. |
| `Atelier.Test.*` **public** | **The helper kit.** Functions a *host's* ExUnit suite imports to set up stubs, actors, drafts, and assertions. |

| Module | Role |
|---|---|
| `Atelier.Tests` | Cases, suite revisions, running them. |
| `Atelier.Tests.Assertion` | One claim about an output, and how to check it. Tiered by how deterministic the check is. |
| `Atelier.Tests.Runner` | Runs a suite against a definition and records the result. |
| `Atelier.Tests.Cassette` | Recorded provider responses, so a suite can run free and deterministically. |
| `Atelier.Tests.Budget` | What a suite run will cost, and what happens when that is too much. |
| `Atelier.Tests.Quarantine` | Demotes a case that keeps flapping. |
| `Atelier.Test` **public** | The host-facing helper kit (33 functions). |
| `Atelier.Test.Suite` **public** | Macro that runs a bundle's cases as ordinary ExUnit tests. |
| `Atelier.Test.StubRuntime` | A runtime that records instead of spending. The workhorse of the library's own suite. |
| `Atelier.Test.ReplayOnlyRuntime` | Serves replay and nothing else. |
| `Atelier.Fixtures` | Named, reusable test inputs for an agent, tool, or composition. |

---

## 7. Traces and observability

| Module | Role |
|---|---|
| `Atelier.Traces` | Reads for the screens; the write path the Collector uses. |
| `Atelier.Traces.Collector` | The single writer, batching captured events. A GenServer — the one real process in the library besides the invalidator. |
| `Atelier.Traces.Capture` **public** | The recording seam every adapter captures through. |
| `Atelier.Traces.Payload` | The stored event format every adapter must produce. |
| `Atelier.Traces.Redactor` | Scrubs secrets before anything is persisted. |
| `Atelier.Traces.Timeline` | Regroups a flat event list into turns, so a UI can show what happened. |
| `Atelier.Traces.PayloadFormatter` | Renders a captured payload for human reading. |
| `Atelier.Correlation` | The host's declared correlation fields, and the single source every layer reads. |
| `Atelier.Correlation.Field` | One declared field, normalised. |
| `Atelier.Correlation.Ambient` **public** | Correlation the process carries, picked up by agents built inside it. |
| `Atelier.Correlation.Links` **public** | Where a correlation value leads, when the host knows. |

---

## 8. Moving definitions around

| Module | Role |
|---|---|
| `Atelier.Bundle` | Everything Atelier stores, as one file: agents, compositions, contracts, cases. |
| `Atelier.Bundle.Snapshot` | A bundle read out of a database. |
| `Atelier.Bundle.Writer` | A bundle written into a database, in raw SQL (so it can run inside a migration). |
| `Atelier.Export` | The deterministic encoder every artifact goes through. |
| `Atelier.Transfer` | Moving definitions between environments, either direction. |
| `Atelier.Transfer.Client` | The calling half. |
| `Atelier.Transfer.Landing` | Where a transferred definition arrives: as a draft, nowhere near live. |
| `Atelier.Transfer.Validate` | Whether a definition from elsewhere can actually run here. |
| `Atelier.Environments` | The registry of peers and the keys to reach them. |
| `Atelier.Files` **public** | Files an agent wrote, read back for checking. |

---

## 9. Schema and migrations

`lib/atelier/schema/*.ex` — 23 thin Ecto schemas. The ones a host actually holds
are documented (`Agent`, `Version`, `Composition`, `CompositionVersion`, `Run`,
`ChangeRequest`, `Trace`, `TraceEvent`); the rest are internal. They are
deliberately thin: business logic lives in the context modules.

`lib/atelier/migration.ex` **public** is what a host calls from its own migration
file:

```elixir
defmodule MyApp.Repo.Migrations.AddAtelier do
  use Ecto.Migration
  def up, do: Atelier.migrate(to: Atelier.current_migration_version())
  def down, do: Atelier.migrate(down_to: 0)
end
```

`lib/atelier/migrations/v1.ex` is the whole schema, in one migration.
`update_definitions/2` and `repin_compositions/2` change published definitions
and arrangements from a migration — the one sanctioned way to publish without a
change request.

---

### On which database

`Atelier.Dialect` holds every difference between Postgres and SQLite —
placeholders and list parameters in raw SQL, how ids and maps are passed,
table and column introspection, JSON defaults, the claim's row lock, prefixes,
and the SQLite boot checks — chosen from the Repo's adapter. Raw SQL is written
once with `$n` placeholders and passed through `Atelier.Dialect.sql/2`. Both
suites run on both databases (`ATELIER_DB=sqlite`); see `docs/sqlite.md`.

---

## 10. The web layer

All under `lib/atelier/web/`. Mounted by the host through `Atelier.Router`; the
host owns authentication and supplies the actor via `conn.assigns[:atelier_actor]`.

**Screens** (`web/live/`): `AgentIndexLive`, `AgentNewLive`, `AgentShowLive`,
`VersionShowLive`, `DraftEditLive`, `ChangeRequestLive`, `CompositionIndexLive`,
`CompositionShowLive`, `CompositionDraftLive`, `CompositionTracesLive`,
`TestingLive`, `ToolCatalogLive`, `TraceIndexLive`, `TraceShowLive`,
`TransferLive`.

**Controllers**: `BundleController` (downloads), `TransferController` (the
serving half of transfer), `MCPController` (the catalog to MCP clients),
`ToolCatalogController`, `TraceController`, `RunsController` (two runs compared
as markdown).

**Shared view code**: `Layouts` (chrome + the stylesheet), `Paths` (link
building from the mount prefix), `Compositions.View`, `Definitions.Show`, `Tools.Show`,
`Traces.Show`, `Files`, and `web/testing/*` (`CaseForm`, `FixtureForm`,
`Messages`, `RunModal`, `RunsView`, `Stubs`, `Targets`).

Two conventions every screen follows:

- `mount/3` derives `prefix` from `session["atelier_path"]` and the actor from
  `session["atelier_actor"]`. Several screens also attach a `handle_params` hook
  to re-derive the prefix; copy that when you add a screen with sub-routes.
- The assistant is wired with three copied clauses (`handle_event("ai_" <> _)`
  and two `handle_info`s). Copy from a neighbouring screen.

---

## 11. The assistant

A chat panel on every screen, backed by an agent that can read that page and act
on it.

| Module | Role |
|---|---|
| `Atelier.Assistant` | The session, the turn loop, the PubSub streaming. |
| `Atelier.Assistant.Surface` **public** | The behaviour: what the assistant can see and do on one screen. |
| `Atelier.Assistant.Surfaces.*` | One implementation per screen (`Index`, `Agent`, `Draft`, `Composition`, `ChangeRequest`, `Case`, `Fixture`, `Contract`, `Runs`, `Trace`, `NewAgent`). |
| `Atelier.Assistant.Context` | The page as text the model can read, within a token budget. |
| `Atelier.Assistant.Tools` | A surface's tool specs as functions the runtime can hand to the model. |
| `Atelier.Assistant.Baseline` | The assistant's own definition as shipped, before a host edits it. |
| `Atelier.Web.Assistant` | The chat panel component. |

To add the assistant to a new screen, implement a surface and attach it in mount.

---

## 12. Mix tasks

| Task | What it does |
|---|---|
| `mix atelier.test` | Runs every stored test case against what this environment resolves. |
| `mix atelier.snapshot` | Freezes the database as a bundle file. |
| `mix atelier.import` | Imports a bundle. |
| `mix atelier.push` / `atelier.pull` | Moves definitions to/from a registered environment. |
| `mix docs.internal` | Builds unfiltered docs (everything, not just the public API). |
| `mix agents.*` | **Deprecated shims** for the three above. Do not use; do not add more. |

Repo-local: `mix precommit` runs `compile --warnings-as-errors`,
`deps.unlock --unused`, `format`, and `test`. There is no CI, so this is the gate.

---

## 13. Running the code

```bash
mix deps.get
mix test          # 824 tests, needs Postgres; the alias creates and migrates
mix precommit     # what to run before pushing
```

The library's own suite lives in `test/` and runs against a real database:

- `test/support/test_repo.ex`, `test_endpoint.ex`, `test_router.ex` stand in for
  a host application.
- `test/support/seed.ex` + `seed/bundle.json` import a set of sample agents,
  tools, middleware, and one composition. Most tests start with `Seed.seed()`.
- `test/support/data_case.ex` and `conn_case.ex` are the two case templates.
- `test/support/tools/*.ex` are four stub tool implementations the seeded
  contracts point at.

The example hosts are in their own repository, `atelier_examples`, one Elixir
project each, every one with its own `mix.exs` and its own Postgres database:
`hello_agent/` — one agent, one tool, the builder mounted at `/atelier`, and
on SQLite too with `ATELIER_DB=sqlite` — and `story_by_hand/` and
`story_driver/`, one composition run by the host's loop and by
`Atelier.Engine.Driver`.

---

## 14. Traps worth knowing on day one

1. **`Atelier.Test` vs `Atelier.Tests`** — see §6. Different things.
2. **Keys vs ids.** Most facade functions take an agent *key* (a string like
   `"support"`). A few take a UUID. Three facade functions are documented as
   taking a key but filter on id, and silently return `[]`:
   `change_requests/2`, `activations/1`, `activation_history/1`. Pass
   `agent.id` to the context module directly.
3. **Percentage rollouts are not wired.** `Activations` can record a 0% publish,
   but `Resolver` reads only `agent.active_version_id`, so a 0% publish routes to
   everyone. Do not rely on the rollout story until it is connected.
4. **A gate holds its own node.** Approving one never opens another, and the
   approval is recorded against the node that was approved. The chain runner
   this replaces got that wrong, and a composition with two gated nodes was the
   case it got wrong.
5. **The seed is the host's data.** `test/support/seed/bundle.json` is a frozen
   export from the first host application, so tests assert on its prompts, its
   agent keys, and correlation fields like `oban_job_id` that mean nothing to the
   library. Do not read those names as library vocabulary.
6. **`AUDIT.md`** at the repo root is a current, line-referenced list of known
   dead code, duplication, and bugs. Check it before you assume something odd is
   intentional.

---

## 15. Where to look for what

| You want to… | Start at |
|---|---|
| Add a field to a definition | `definition.ex`, then `Definition.Diff`, the draft editor, and a migration |
| Change what blocks publishing | `ChangeRequests.blockers/2` |
| Add a screen | `web/router.ex`, a new `web/live/*.ex`, `Paths`, and a `Surfaces.*` if it needs the assistant |
| Add a tool | Implement `Atelier.Tool`, list it in `config :atelier, tools:`, create the contract in the catalog |
| Support a new provider | `Atelier.Providers` and `Runtime.Sagents.build_model/3` |
| Change what a trace records | `Middleware.Observability`, then `Traces.Payload` and `Redactor` |
| Understand a failing composition | `docs/compositions.md`, then `Engine` and `Engine.Node` |

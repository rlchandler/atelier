# Development plan

*The execution plan for `docs/packaging-plans.md`. Written against `bb61ba7`,
host `ai_teammate` pinned to `v0.2.4`.*

## Decisions taken

These were settled before the plan was written and everything below assumes
them. Revisiting one means revisiting the phases that depend on it.

| Decision | Answer | Consequence |
|---|---|---|
| Who orchestrates | **Atelier owns it.** `Runtime` shrinks to "run one agent turn." | Cost stays linear at `patterns + frameworks`. |
| One engine or N runners | **One engine**, patterns as templates over it. | Gate, retry, verify and attempt bookkeeping implemented once. |
| Single-agent loops | **A composition of one node is still a composition.** | No second mechanism for ReAct and reflection. |
| Second adapter | **LangChain-Elixir, without Sagents.** | Phase 4 is cheap; see the blind spot it leaves, below. |
| Host during the rebuild | **ai_teammate goes dark after phase 1**, fixed once at the end. | The library's own suite is the only safety net from phase 2 on. |
| Naming | **Composition and Pattern only.** Run, Review, Agent, Tool, Version stay literal. | Both new words are already atelier terms, so no glossary is needed. |
| `Definition.middleware` | **Stays neutral. No `extensions` field yet.** | Decided during phase 1, reversing this plan's original item 1.5 — see below. |
| First release scope | **Four patterns:** chain, graph, router, parallel+judge. | Covers linear, branching, conditional, concurrent. The rest are additive. |
| Who is building it | **Claude Code implements every phase**, with you reviewing at phase boundaries. | See "How this runs" below. |
| Node identity | **A generated id plus an author label.** | Renaming a node is free and its run history survives. |
| Data between nodes | **A shared state map; handoff modes are sugar over it.** | Supervisor, swarm and plan-and-execute become expressible. |
| Fan-out concurrency | **`Engine.run/3` runs a ready set concurrently by default.** | Buys real parallelism; costs the safeguards in §Engine model. |
| Checkpoints | **Stop and report at every phase boundary.** | No phase starts without your word. |

## The conditions that make this cheap

Three facts decide the shape of this plan, and all three expire:

1. **Nothing is released.** Not Atelier, not ai_teammate. No production database
   anywhere, so every schema change is a drop-and-recreate and no data migration
   needs writing.
2. **There is exactly one consumer**, and it pins a tag.
3. **Development is stopped.** No feature work is racing this.

If ai_teammate ships mid-plan, the remaining phases get materially more
expensive and the schema phases get the worst of it.

---

## How this runs

Claude Code implements every phase below. You review at phase boundaries, and
**no phase begins without your word** — a phase ends with a report of what
landed, what it cost, and anything it turned up that the plan did not predict.

Within a phase the work is autonomous: decisions get made and written down
rather than queued for you. Item 1.5's cancellation is the template — the plan
said one thing, implementation showed otherwise, and the reversal was recorded
with its reasoning and the risk it accepted.

Because the hands are agent sessions and the judgement is yours, the plan
optimises for a different thing than a normal roadmap: **every work item has to
be checkable without re-reading the diff.**

Four rules that follow:

1. **A work item is one session's worth of context.** 187 modules do not fit in
   a session. Items are scoped to a subtree — "remove LangChain from
   `lib/atelier/traces/`", not "remove LangChain."
2. **Done conditions are mechanical.** A grep that must return empty, a test
   count that must go up, `mix precommit` green. "Looks right" is not a done
   condition, because you will not be reading every line.
3. **Tests come before the refactor, not after.** An agent will happily make a
   weak suite green. This is why phase 1.5 exists as its own phase rather than
   as cleanup at the end.
4. **The decisions that outlive the code are yours, made up front.** The node
   model, the state model and the concurrency default are settled below rather
   than discovered mid-phase, because those are the ones a wrong guess freezes
   into a schema. Everything downstream of them is implementation.

**Sizing** below is given in work items rather than developer-weeks. Mechanical
phases compress a great deal; phase 2 does not, because its cost is in getting
the model right rather than in typing.

---

## The engine model

Settled, and phase 2 builds against this rather than discovering it.

### A node is an id and a label

The topology stores `%{"id" => "n_7f3a", "label" => "Terraform Generator", ...}`.
The id is generated once, never reused, and never changes. Everything that
refers to a node — a run row, a trace, a path assertion, a diff — refers to the
id; everything a person reads shows the label.

This is what makes renaming free: a node relabelled after a hundred runs keeps
those runs, and a path assertion written against it still means what it meant.
The editor's job is to keep ids stable across reordering and relabelling, which
is the one place this costs anything.

### State is shared, and handoff is sugar over it

A composition run carries one state map. A node declares what it reads and what
it writes; the engine passes the read keys in and merges the written keys back.

The chain vocabulary survives as presets: `accumulate` means "read everything
prior nodes produced", `last_message` means "read the immediately preceding
node's output". A chain author never sees the state map; a supervisor author
needs it, because a supervisor choosing the next specialist has to see what the
last one already tried.

Rules worth stating once: a node may only write keys it declared, two nodes in
the same ready set may not declare the same write key, and a join node reads
the union of its predecessors' writes. The first two are validated when a
composition version is created, which is where an illegal topology should be
refused — not at run time, with half a run already spent.

### `run/3` runs a ready set concurrently

When a fan-out makes three nodes ready, `Engine.run/3` runs all three at once.
A parallel pattern is parallel without the caller arranging it.

That choice brings three obligations, and phase 2 owes all three:

1. **Node claiming is not optional.** Every node is claimed with a
   status-conditional update before it runs. This was already planned for the
   two-driver case; with in-process concurrency it is load-bearing.
2. **Database ownership must be handed to the spawned tasks.** Under Ecto's
   sandbox a task started by a test process has no connection unless it is
   given one. The engine passes ownership explicitly, and a test proves a
   fan-out works inside the sandbox — otherwise every parallel pattern is
   untestable.
3. **Concurrency is capped, and the cap is the host's.** `max_concurrency`
   defaults to the size of the ready set but is settable per run and per
   composition, because three nodes at once is three provider calls at once and
   a host on a rate limit needs to say so.

### What the prototype found (item 2.0, done)

A throwaway prototype ran a chain, a parallel-and-judge and a repeated node in
memory — readiness, state merge, write conflicts and concurrency are algorithms
rather than storage, so a scratch schema would only have slowed the answer.
14 assertions, all passing. The model holds. Four things it settled that the
model above only implied:

**The merge must be single-threaded.** Concurrent nodes return what they
produced; the parent process merges. If tasks wrote shared state directly, two
nodes writing disjoint keys would still race on the map itself. The engine
spawns for the *work* and merges in one place.

**Write conflicts are statically decidable, and the rule is not over-strict.**
Two nodes can be ready together exactly when neither reaches the other through
the edges, so a version that lets two concurrent nodes claim the same write key
is refused when it is created. Sequential nodes may reuse a key freely — a
three-node chain all writing `:text` is legal, because they never race — which
matters, since the alternative would have forced every chain step to invent a
unique key.

**A relabel touches nothing but the topology.** Confirmed rather than assumed:
the run record, the log and every reference are ids.

**Reachability needs cycle detection, and the plan missed it.** The prototype's
`reaches?/3` recurses through successors and would not terminate on a cyclic
topology — which is exactly what a reflection loop is. Loop patterns are
post-release, so this does not block phase 2, but **item 2.6 owes a cycle-safe
reachability check** rather than the naive one, because the write-conflict
validator runs on every composition version and a cyclic topology must be
refused or handled, never hang.

The prototype is deleted. Its findings are here; its assertions are rebuilt
against the real engine in 2.5 and 2.6.

---

## Phase 1 — Neutralise the core ✅ **done**

Dependencies only. No schema changes, no renames, so this phase is safe to run
at speed.

| # | Item | Done when |
|---|---|---|
| 1.1 | Extract the four domain helpers out of `Web.Testing.*` — `Messages.text_of/1` and `Targets` into `Atelier.Transcript`, `FixtureForm.errors/1` into a shared changeset helper | No module outside `lib/atelier/web/` matches `Atelier\.Web\.` |
| 1.2 | Define the stored trace payload format from Spike B; make `Traces.Serializer` an adapter concern behind it | `lib/atelier/traces/` has no LangChain reference |
| 1.3 | Strip LangChain from `Timeline`, `Middleware.Observability`, `Providers`, `Tool`, `Assistant.Tools` | `grep -rl LangChain lib` returns only the adapter |
| 1.4 | Strip Sagents from the other 13 modules; `Providers` keeps the table and hands construction to the adapter | `grep -rl Sagents lib` returns only the adapter |
| ~~1.5~~ | ~~`Definition.middleware` → `Definition.extensions`~~ — **cancelled, see below** | — |
| 1.6 | Resolve the two disagreeing `text_of` implementations into one | One implementation, tested for the thinking-part case |

### Why item 1.5 was cancelled

The plan assumed `middleware` was Sagents-shaped and had to move into an
adapter-keyed `extensions` map. Implementing 1.3 showed otherwise: a middleware
entry is `%{"name" => "Summarization", "config" => %{}}` — a neutral name and a
config map, with nothing framework-shaped stored — and after 1.3 the resolution
of a name to a module is already the adapter's job through
`c:Atelier.Runtime.middleware_catalog/0`. A definition naming middleware the
configured runtime cannot supply is refused by the publish gate, which is the
correct behaviour and already works.

Moving it would have cost the gate's middleware blocker, the diff's middleware
rendering and the draft editor's middleware panel, all rebuilt against an
opaque blob, in exchange for nothing the neutral reading does not already give.

**`extensions` is deferred rather than rejected.** Some adapter will eventually
want to store something with no neutral meaning — a LangGraph checkpointer, an
Assistants thread id — and there is nowhere for it today. The decision is not
to design that hatch against a guess.

**The risk this accepts:** phase 4's second adapter may discover the need after
the schema is frozen in phase 2. **Phase 4 owns watching for it**, and if it
appears, adding a jsonb column to `atelier_agent_versions` is a small migration
while nothing is released — which is the same bet the rest of this plan makes.

**Host impact:** none, now that the definition format is unchanged. Tag
`v0.3.0` and update ai_teammate one final time before it goes dark.

---

## Phase 1.5 — Harden the chain tests ✅ **done**

A phase of its own because the host is about to go dark and these tests become
the only evidence the engine rewrite preserves behaviour. Doing this after the
rewrite would prove nothing.

| # | Item | Done when |
|---|---|---|
| 1.5.1 | Rewrite the two tests that currently assert bugs — `chains/runner_test.exs:360` (errored attempts vanish) and `publish_test.exs:340` (0% publish routes to nobody) — to assert the *correct* behaviour and be marked failing-by-design | Both are red, deliberately, with a comment naming the phase that fixes them |
| 1.5.2 | Add the coverage that does not exist: a two-gate chain, a chain whose step errors then retries, concurrent `advance` on one run | New tests pass against the *current* runner where the behaviour is already correct, and red where it is not |
| 1.5.3 | Characterisation tests: record the current runner's exact `execution` map and step-run rows for three representative chains, assert the engine reproduces them | Three golden files committed, a test that diffs against them |

The characterisation tests are the real net. They will catch the accidental
behaviour changes that an engine rewrite produces and a human reviewer misses,
and the deliberate changes show up as exactly three expected diffs.

**Done when** the chain suite is trustworthy enough that green means "behaviour
preserved" rather than "nothing obviously exploded."

---

## Phase 2 — Compositions and the engine (the long pole)

The centre of the work. Built against §The engine model, which is settled.

| # | Item | Done when |
|---|---|---|
| 2.0 ✅ | Throwaway prototype of the node/state/ready-set model, running a chain and a parallel-and-judge | **Done.** The model holds; see §The engine model for what it found, including the cycle-detection gap now owed by 2.6 |
| 2.1 ✅ | Squash 24 migrations into one `V1` creating the new schema directly | One migration file; the `origin_column` probe, the rename shims and the 24-clause dispatch are gone |
| 2.2 ✅ | `atelier_compositions` and `atelier_composition_versions`, with `pattern` and a `topology` jsonb carrying node ids and labels | Tables exist; `atelier_chains` does not |
| 2.3 ✅ | Run record becomes a graph: `node_id`, `iteration` and `predecessor_run_ids` on runs; `composition_run_id`, `node_id`, `iteration`, `node_label` on traces | **Done.** The graph columns exist and are tested. `step_position` and `chain_run_id` are still written by the chain runner and are removed with it in 2.10 — see below |
| 2.4 ✅ | Widen `subject` to `agent \| tool \| composition` across fixtures, cases, runs, test runs, suite revisions | No `chain_id` column remains |
| 2.5 ✅ | `Atelier.Engine`: `start/3`, `ready/1`, `advance/2`, `advance/3`, `approve/3`, `retry/2`, `run/3` | Node claiming by status-conditional update; per-node gates |
| 2.6 ✅ | Shared state: declared reads and writes, merge on completion, union at a join | Illegal topologies refused when a version is created, not at run time. Reachability is cycle-safe |
| 2.7 ✅ | Concurrent `run/3` with `max_concurrency`, and sandbox ownership passed to spawned tasks | A fan-out test passes inside the Ecto sandbox |
| 2.8 ✅ | `Engine.Driver` and `Engine.Host`, with pattern-declared driver events | `examples/hello_agent` still shows both the manual loop and the driver (now `atelier_examples/story_by_hand` and `story_driver`) |
| 2.9 ✅ | `Patterns.Pattern` behaviour and registry, Chain as the only implementation | Chain passes the phase 1.5 suite, and the three golden files are reconciled deliberately |
| 2.10 ✅ | Delete `Chains.Runner`, `Chains.Driver`, `Chains.Host` | **Done.** No chain module, column, route or bundle section remains; the suite is green with no exclusion for chain behaviour — see below |
| 2.11 ✅ | Composition screens, and the draft API they edit through | **Done.** Index, live arrangement, draft editor and a run node by node; the editor's four operations go through the pattern. A chain renders as it did, and a composition can be authored, edited, proposed and published from the builder |
| 2.12 ✅ | Node-path assertion kinds | **Done.** Five structural kinds — completed, not run, before, exact path, attempts — and three of them offered in the case form without opening the advanced builder |

**Item 2.3's done-condition was amended.** It read "no `step_position` column
remains anywhere", which cannot be true while the chain runner still writes
one — and the runner survives until 2.10 so that the suite has something
working to compare against. The graph columns are added alongside; the old
ones are dropped in 2.10, in the commit that removes their last writer. The
alternative was to give chain steps synthetic node ids for two items' worth of
work, which would have meant inventing identity for something that does not
have it yet.

**The golden files will change**, and that is expected: the run record gains
`node_id` and `iteration` and loses `step_position`. Each change is reconciled
in the commit that causes it, with the reason in the message — never
regenerated wholesale to make a failure go away.

**Item 2.10's done-condition was amended.** It read "the four `:phase2` tests
go green and their tags come off". Three of them asserted that the chain
runner's gate and ordering bugs were fixed, and the runner was deleted rather
than fixed; `test/atelier/engine_test.exs` asserts the same three behaviours
against the engine, which is the evidence those tests existed for. The fourth
is about percentage rollouts, which phase 2 never touched: it keeps its tag,
now named `:unwired`, and the gap is still real.

**Item 2.10 found four things the plan did not have in it**, each fixed in it
rather than deferred, because each one made a composition less than a chain
had been:

  * **A version did not record what the run supplies.** `supplied` was a
    validation argument that was thrown away, so a re-pin or a second version
    was checked against an empty contract and refused. It is a column now.
  * **Nothing pinned a node to an agent version.** `create_version/3` stored
    whatever it was handed, so every node followed live and a published
    composition was not frozen. It pins at creation unless the node says
    `follow_live`.
  * **The resolver had no way to ask for a version.** `resolve/2` took
    `version:` and ignored it, so a pin resolved to live anyway. It resolves
    the pinned version, uncached, and raises rather than falling back.
  * **The bundle lost its compositions.** The writer's chain clause went out
    with the chain modules, so a bundle carrying compositions imported none of
    them and a restore lost every arrangement. Restored as a compositions
    section carrying the pattern and the topology.

**Item 2.11 gained the draft API**, which item 2.10 found missing:
`Chains.open_draft/save_draft` went with the chain modules and the engine never
needed them, so a composition could not be proposed at all. `Compositions`
now owns the lifecycle — author, open, save, discard — and the screens call it.

**The editor is the pattern's, not the screen's.** `Pattern` gained three
optional callbacks: `authored/1` turns a stored topology back into the form a
person edits, `edit/3` applies one of four operations to it, and `settings/0`
says what a node's form offers. The draft screen knows add, remove, move and
settings, and nothing about any pattern's shape — which is what makes the next
pattern a module rather than a module and a screen.

**Item 2.11 found four more things**, each fixed in it:

  * **`Runs.composition_runs/1` matched `subject == "chain"`**, so it returned
    nothing at all and the traces index would have been permanently empty.
  * **A change request's subject could not be a composition.** The schema still
    validated `~w(agent chain)`, so every composition proposal was refused by a
    changeset error nobody would have read as that.
  * **A draft could be made live.** `activate/2` took any version, so a draft
    could be published by accident and then deleted by discarding it, taking
    what production runs with it. It refuses a draft now.
  * **Two nodes could share an id.** The topology rules checked edges, writes
    and reads, and not the identity everything else is keyed by — a duplicate
    would have made the claim index refuse the second node to run.

**Risk:** highest of any phase, which is why 2.0 exists and why phase 1.5 came
first.

**Phase 2 is done.** One engine, one pattern on it, the chain vocabulary gone,
the screens rebuilt, and the path a run took is something a case can assert.
800 tests, no failures, and the example host runs on the engine both ways.

## Phase 3 — Split the packages ✅

Mechanical once 1 and 2 are done, and it failed loudly where they were not.

| # | Item | Done when |
|---|---|---|
| 3.1 ✅ | `atelier_spec` out of the bottom | **Done.** 21 modules, one dependency (`jason`), no Ecto and no framework |
| 3.2 ✅ | `atelier_web` off the side | **Done.** 54 modules; `atelier` has no Phoenix |
| 3.3 ✅ | `atelier_sagents` off the other side | **Done.** Sagents and LangChain are its dependencies, not the control plane's |
| 3.4 ~ | `atelier_test` for the helper kit | **Amended twice.** No fifth package — the kit ships from `atelier`, which is what later made the repository split possible |
| 3.5 ✅ | `Atelier.Ports`, a cross-package boundary test, generated API prose | **Done.** 12 ports, checked against the compiler in both directions |

**It was an umbrella, and that was wrong — see the amendment below.** The
reasoning at the time: each package's suite has to live with its package, and a
flat layout would need `atelier` to depend back on `atelier_web` in its test
environment, which Mix refuses as a dependency cycle whatever the environment (a
two-file experiment confirmed it before any code moved). So: a root project,
four apps, one `_build`, one lockfile, and `mix test` at the root running all
four suites. What that argument missed is that the cycle was a *test-support*
cycle, and test support can ship.

**Amendment, after phase 5: five repositories, not an umbrella.** An umbrella
child that depends on a sibling cannot be published. `mix hex.build` does not
refuse it — it drops the sibling under *"Dependencies excluded from the package
(only Hex packages can be dependencies)"* and builds a tarball that fails at the
consumer's first compile. Verified three ways before anything moved.

That is fatal for a library meant for release, and no amount of later work makes
an umbrella publishable: the only fix is the split itself. Doing it after a
release would mean breaking every consumer's dep line; doing it now costs a day.

So: `atelier_spec`, `atelier`, `atelier_web`, `atelier_langchain`,
`atelier_sagents`, one repository each, history preserved through
`git subtree split`.

The cycle the umbrella existed to dodge is gone because the kit that caused it
now ships. `lib/atelier/test/` — the seed, the cases, the stub runtime, the stub
tools, the conformance suite, and `Atelier.Test.Boundary` — is part of the
`atelier` package, so the four other repositories get it as an ordinary
dependency. Each keeps a `test/support/` of only what is truly local: a repo and
its migration, and in `atelier_web` an endpoint and a router.

What each repository gained: its own `config/config.exs` and `config/test.exs`
(the host it pretends to be — repeated rather than shared, because a config file
cannot read one out of a dependency before that dependency is compiled), its own
`mix.lock`, its own README, its own doc set, and its own boundary test.
`config/doc_groups.exs` is gone with the single doc set it fed; each `mix.exs`
now holds its own groups, and the two repositories with a list to disagree with
check theirs against it.

Sibling versions are one variable, `ATELIER_DEPS`: `hex` for the version
requirement Hex publishes, `path` for the checkout beside this one, and git
otherwise, which is what works before the first release. `ATELIER_DEPS=hex mix
hex.build` is the check that the split did what it was for — the sibling appears
under *Dependencies* instead of under *excluded*.

**Item 3.4 was amended.** `atelier_test` would be the same cycle:
`Atelier.Test` is the library's own suite's first consumer, and a package
holding it would have to depend on `atelier` while `atelier`'s suite depends on
it. It ships from `atelier` either way, so what the fifth package would have
bought is a `mix.exs`. The boundary test still keeps it out of deployed code,
which is the guarantee that mattered.

**What the split found.** Four leaks the compiler could not see before, because
everything was one package:

  * the facade and `Atelier.Test` called the Sagents adapter directly — both go
    through the runtime now, which gained `chat_model/2`, `rebuild_request/1`
    and `capture_middleware/1` as optional callbacks;
  * `Atelier.Observability` named the capture middleware's module, which is a
    framework's decision about its own turn loop;
  * `Atelier.Environments` used `Plug.Crypto`, which had arrived with Phoenix by
    accident and is now a declared dependency of its own;
  * `Atelier.assistant_surfaces/0` listed modules from the builder.

And twenty-two tests in the wrong package, every one of them a framework test
wearing the control plane's name. Three files split in half, each half naming
the other, because both halves are real: the control plane guarantees that it
*asks* the adapter, the adapter guarantees what comes back.

`Atelier.Test.FrameworkStub` is the honest consequence: a suite that cannot depend on a
framework cannot configure one, so it configures a stand-in that reports the
middleware catalog the publish gate needs and refuses to run anything.

**Done when** — checked, not assumed: a scratch app depending on `atelier` alone
imports a definition, resolves it, and runs it through a runtime of its own.
`mix.lock` has no `phoenix`, no `phoenix_live_view`, no `plug`, no `sagents` and
no `langchain` — only `phoenix_pubsub`, which is a package rather than a web
framework.

803 tests across the four suites, no failures. 895 across the five repositories
after the amendment.

---

## Phase 4 — The LangChain-Elixir adapter ✅

Before the pattern library and before any release.

**Done when** the same composition runs end to end under both adapters and
produces comparable runs and traces. It does: `Atelier.AdapterParityTest`, in
`atelier_sagents` because that is the package with both, runs one two-node
composition under each and compares the status, the path, what every node was
handed and answered, the shared state, and the trace events.

`atelier_langchain` is the adapter, and it is more than the phase asked for —
`run/3` in all three modes, `build/2`, `chat_model/2`, `rebuild_request/1`, and a
trace in the phase 1.2 format.

**It sent us back to phase 3 for half a day, which is the phase doing its job.**
Everything LangChain-shaped left the Sagents adapter: models, tools, messages,
replay. `atelier_sagents` depends on `atelier_langchain` now, which mirrors
reality — Sagents is a layer on LangChain — and the Sagents adapter went from 915
lines to 613, all of them about an agent, its middleware and its state.

The single most useful finding: **the "neutral" message format was Sagents'.**
`serialize_messages/1` called `Sagents.Persistence.StateSerializer`, so the shape
`Atelier.Traces.Payload` describes was whatever Sagents writes into its own state
rows. It is `Atelier.Runtime.LangChain.Messages` now, with the same shapes so
every stored trace still reads.

**Four bugs**, each found by writing the second adapter and none findable
without it:

  * `:chat_model` was ignored by replay, so a host that resolves models through
    its own config layers got a different model in a replay than in a run;
  * a structured tool result read as empty text, and every tool in the seeded
    catalog answers with a map — so the transcript showed a blank result for all
    of them;
  * LangChain's `:while_needs_response` accepts `max_runs:` and never checks it,
    which is unbounded spend on a model that always calls a tool.
    `Atelier.Runtime.LangChain.Bounded` puts the framework's own cap step back;
  * `with_fallbacks:` is opted into by the key's presence, so passing it as nil
    routed every run through the fallback machinery.

**`Atelier.Test.RuntimeConformance`** is new and was not in the plan: the suite
every adapter passes, holding the library's half of the contract in one place
rather than once per adapter. Both shipped adapters run it, and a third writes
two functions to join. It takes its chat model from the adapter, because a model
is a framework's struct.

**The Spike B blind spot is covered on paper**, as the plan said it had to be:
`docs/trace-format-review.md` reads the format against a provider-direct adapter
— Anthropic and OpenAI over HTTP, no framework. Verdict: neutral, given three
mappings that are an adapter's own business. It found one real defect —
`max_tokens` was read by `captured_definition/2` and never written by any
adapter, so a capture could not rebuild a request for a provider that requires
one — one ambiguity now written down, and one gap left open on purpose (cache
token usage has nowhere to go).

826 tests across the five suites, no failures.

---

## Phase 5 — Four patterns ✅

Additive, on a stable engine and a frozen schema — and it was, apart from the one
thing the plan's own table said the router would prove.

| Order | Pattern | Proved |
|---|---|---|
| 1 ✅ | Graph | the engine's native form, and two rules of its own |
| 2 ✅ | Router | conditional out-edges, and that the engine had to learn to skip |
| 3 ✅ | Parallel + judge | fan-out and join, in a real pattern |
| 4 ✅ | Chain | done in phase 2, unchanged |

**Done when** each pattern has a round-trip test — author, publish, run, trace,
diff — and at least one path assertion. Each has all six.

**The router needed engine work, and that was the finding.** `"when"` on an edge
had been in the topology's documentation since phase 2 and nothing evaluated it.
Evaluating it is half the job; the other half is that a branch nobody took has to
*settle*. Without that a router's run waits forever on the road not taken — and
given how `finish/1` read, reported completed with half its nodes in no state at
all. `ready/1` now asks whether every node before this one settled *and* whether
an edge into it was taken; an unmatched node is recorded as skipped, with a
reason, and its successors inherit that.

`Atelier.Compositions.Condition` is the vocabulary: five forms and no expression
language, because a condition is reviewed by a person and run by a worker nobody
is watching.

**What each pattern refuses is the part that earned its keep.** The universal
topology rules cannot express "a branch may not read another branch" or "a judge
reads every worker" — both are legal everywhere else, and both mean a broken
arrangement here.

**Three defects, found by the patterns:**

  * a node's own `prompt` was dropped when it ran first, which is exactly where a
    router's classifier lives;
  * a `brief` was silently dropped from every parallel-and-judge, because a map
    with one also matches the clause without one;
  * the stub runtime recorded no traces, so the trace leg of a round-trip could
    not be tested without a framework. It records now, in the real format.

**The editor gained edges.** Four operations could not express one, so a graph
was not editable. `:connect` and `:disconnect` are part of the pattern contract,
and the draft screen has an Edges panel that says what feeds what and on what.

Reflection, supervisor, plan-and-execute, hierarchical, swarm and
supervisor-with-specialists remain post-release and still need no schema change.
That was the point of the ordering, and it held: three patterns landed as
additions to a package, with no migration and nothing a host would have to change.

876 tests across the five suites, no failures.

---

## Phase 6 — Rehabilitation, host, release ~

**All six must-fix items are done, the host application is back, and the release
prep is done bar the cosmetics.** What each one turned out to be is below, and
the commits carry the detail.

**Every must-fix item was a real defect, and four were worse than the audit
knew.** Authorization: the regression library took no actor at all, so a viewer
who reached the screen could author the cases that gate a publish. Transactions:
seven of them, and publish could leave a version marked `published` that nothing
routed to. The Collector lost data two ways that compounded — a restart re-used
`seq: 0`, violated the unique index, and discarded the whole batch including
every healthy trace in it. The Redactor missed four spellings of the same secret.
The shims went, and the boundary check's exemption turned out to be shaped
exactly like the thing it was meant to catch, with a deprecated shim sitting in
it.

**Bringing the host back found nine more bugs, all of them shipped.** This is
the phase's real lesson and the reason the item was worth its budget: none of
these were visible from inside the library.

  * `Engine.Host.on_node/4` documented five events and the engine fired none of
    them, so a host's audit rows, chat cards and working-directory setup ran
    silently;
  * the engine never repaired, although `Engine.Node`'s own first line said it
    did — and `rewind/3` for "repair from an earlier node" did not exist either,
    so the host's plan node could not send its Terraform node back;
  * `retry/1` could never work: the claim's iteration came from a map only
    written on *completion*, so a retry collided with the failed row and
    `drive/2` looped forever;
  * `claim/2` answered `:taken` for every possible failure — literally
    `if taken?(errors), do: :taken, else: :taken`;
  * a fan-out could silently drop a node on a `seq` collision and complete
    without it;
  * a host's `build_opts/2` could redirect which row the engine wrote into,
    because `run_id` means one thing to a correlation table and another to
    `Runs.run/4` — so every node of a composition recorded into one row;
  * `on_node(:completed, ...)` handed the host a struct taken before the node
    ran, so the execution it reported was empty;
  * a composition's test case could never have run: the runner passed a
    `%Fixture{}` where the engine wants state, and `approve: true` as though the
    engine knew it;
  * `TestSuiteRevision` still validated its subject against `~w(agent chain)`.

And the squash made the library **uninstallable**: every host that migrated one
version per file raised on a fresh database. Found by installing it.

**Still open, deliberately:** the cosmetic renames below, splitting the
2,400-line screens test, and one shared setup helper replacing the copies. None
of them changes behaviour, and each is a large diff across a suite that is
currently green.

**Must fix before release** (all itemised in `AUDIT.md`):

- Authorization on writes: `ToolCatalogLive` and `TestingLive` never inspect the
  actor; `Tools.upsert/1`, `Fixtures.*`, `Tests.*`, `Runs.review` take none.
- The missing transactions in publish, draft discard, composition draft, bundle
  import.
- `Traces.Collector`: unbounded `seqs` growth, and the restart path that drops a
  whole batch.
- `Redactor` misses `x-api-key`, `client_secret`, `cookie`, `*_api_key`.
- Delete the `mix agents.*` shims and `Atelier.Tests.ExUnit`; fix
  `mix atelier.test --refresh`, which calls a deprecated task.
- Fix the boundary test's exemption prefix, which hides `lib/atelier/tests/**`
  from its own check.

**Test suite rehabilitation.** Most of it rides along free, since phases 1, 2
and 5 touch nearly every test file anyway:

- Replace the frozen ai_teammate export in `test/support/seed/bundle.json` with
  a library-owned seed: neutral keys, neutral prompts, three sample tools rather
  than four Terraform ones, correlation fields that are not `oban_job_id`.
- One shared setup helper built on `Atelier.Test`, replacing ten copies.
- Split the 2,907-line `web/screens_test.exs`; rename feature-named files to
  mirror `lib/`.
- Fix or delete the five broken `Atelier.Test` helpers; delete the twelve with
  no caller.

**Bring ai_teammate back.** This is the phase's largest single item and it has
been deferred since phase 1: compositions, `Engine.Host`, the three-package
dependency, regenerated seeds and migrations, and its ten remaining Atelier
tests. Budget for it properly — it is a week, not an afternoon.

**Cosmetics, last:** `Tests` → `Suites`, schemas under their contexts, `Export`
folded into `Bundle`, `Environments` under `Transfer`, the three observability
homes consolidated.

**Release prep:** real GitHub URLs in `mix.exs` (still
`github.com/example/atelier`), drop the `priv` entry naming a directory that
does not exist, CI running `mix precommit` for every package, and the README and
`docs/chains.md` rewritten around compositions.

---

## Dependencies

```
1   neutralise core ............. ✅ done    → v0.3.0, host updated, then dark
1.5 harden chain tests .......... ✅ done    → 4 red specs, 3 golden files
2   compositions + engine ....... blocks 4, 5   ← next, the long pole
3   split packages .............. blocks 4
4   LangChain-Elixir adapter .... may send work back to 1 or 3
5   four patterns
6   rehab + host + release
```

Each arrow is a checkpoint: the phase ends, a report goes out, and the next one
waits for your word. Phase 2 dominates the remaining path.

## Rules while this is in flight

- **`mix precommit` green before any work item is considered done.** It is the
  only gate, since there is no CI until phase 6 and no host watching until then.
- **ai_teammate stays dark from phase 1 to phase 6, deliberately.** Do not
  half-fix it along the way; a partially-migrated host is a second broken thing
  to reason about, and it will not catch anything the library suite does not.
- **Schema changes only in phase 2.** A later phase wanting one means the model
  is wrong, and that is worth stopping for rather than amending `V1`.
- **Never commit a path dependency** in the host's lock file. `ATELIER_PATH` is
  for local work, as its own `mix.exs` already says.
- **`atelier_examples` updates alongside** any change to what a host writes:
  `hello_agent` for a single agent, and `story_by_hand` and `story_driver` for
  the manual loop and the driver. That pair is the documentation for the
  execution seams, and the examples are the only hosts that stay alive while
  ai_teammate is dark — so treat them as the canary.
- **`AUDIT.md` gets updated as findings are fixed**, not left to describe a
  codebase that no longer exists.
- **A phase boundary is a full stop.** The report says what landed, what the
  golden files did, and anything the plan failed to predict. Work does not
  roll into the next phase on its own.
- **A decision made mid-phase gets written into this document**, with its
  reasoning and the risk it accepts, in the commit that acts on it. Item 1.5's
  cancellation is the shape of that.

## What "release-ready" means

1. Two runtime adapters running the same composition and producing comparable
   traces.
2. Four patterns: chain, graph, router, parallel+judge.
3. A host can depend on `atelier` with no Phoenix in its dependency tree.
4. No known correctness bug in the engine's gate, retry or attempt bookkeeping,
   and the three characterisation tests from phase 1.5 green.
5. Authorization enforced on every write the builder exposes.
6. A test seed owned by this library rather than inherited from a host.
7. ai_teammate back on `main`, green, on the three-package dependency.
8. `mix precommit` green for every package, in CI.

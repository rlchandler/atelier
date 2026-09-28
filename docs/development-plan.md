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
| Who is building it | **One person with Claude Code sessions.** | Changes how work items are shaped — see "Working method" below. |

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

## Working method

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
4. **Put your own hours where agents are weak.** They are strong at mechanical
   churn: renames, module moves, test rewrites, package splits. They are weak at
   deciding the node model or whether a seam is in the right place. Phases 0 and
   2's design work is yours; phases 1, 3 and 6 are mostly theirs.

**Sizing** below is given in work items and a rough session count rather than
developer-weeks, because the two do not track each other here. Mechanical phases
compress a great deal with agent help; design phases barely compress at all.

---

## Phase 0 — Prove the engine model (yours, ~1 week)

The decisions are made. What remains is the one genuine unknown, and it is a
design question, so it is your time rather than a session's.

**Spike A — the engine model.** Scratch branch, scratch schema, deleted
afterwards. Implement the node/edge/ready-set engine well enough to run two
patterns that stress opposite ends of it: a **chain** (linear, the thing that
must keep working) and **parallel-and-judge** (fan-out, and a join node with two
predecessors, which is precisely what today's `parent_run_id` and
`step_position` cannot express). Add **reflection** if time allows, because it
is the pattern that revisits a node and so proves `iteration` is needed.

Come out with concrete answers to: what is a node id and is it stable across
versions; how is a join node's readiness computed; where does shared state live
and who may write it; what does the run record look like for a fan-out, a join,
and a second visit to the same node.

**Spike B — the trace payload format.** LangChain-Elixir as the second adapter
leaves a blind spot: it shares LangChain's message structs with the Sagents
adapter, so both adapters would happily emit LangChain-shaped traces and the
"neutral" format could stay accidentally coupled without anything failing. Close
it cheaply here, on paper: write down the stored trace payload shape, then check
it against a third target you are *not* going to build — a provider-direct
adapter calling Anthropic's API straight. If the format can express that
adapter's messages, it is neutral. If it cannot, fix it now, while there is one
adapter instead of two.

**Done when** both spikes have written answers and the ready-set API and run
record are sketched concretely enough to hand to a session.

---

## Phase 1 — Neutralise the core (~6 work items, mostly sessions)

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

## Phase 1.5 — Harden the chain tests (~3 work items)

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

## Phase 2 — Compositions and the engine (yours and sessions, the long pole)

The centre of the work, and the one phase where the design is yours before the
churn is theirs.

| # | Item | Done when |
|---|---|---|
| 2.1 | Squash 24 migrations into one `V1` creating the new schema directly | `lib/atelier/migrations/` has one file; the `origin_column` probe and rename shims are gone |
| 2.2 | `atelier_compositions` and `atelier_composition_versions`, with `pattern` and a `topology` jsonb | Tables exist; `atelier_chains` does not |
| 2.3 | Run record becomes a graph: `node_id` + `iteration` replace `step_position`, add `predecessor_run_ids`, keep `parent_run_id` and `seq` | Same treatment on `atelier_traces` |
| 2.4 | Widen `subject` to `agent \| tool \| composition` across fixtures, cases, runs, test runs, suite revisions | No `chain_id` column remains |
| 2.5 | Build `Atelier.Engine`: `start/3`, `ready/1`, `advance/2`, `advance/3`, `approve/3`, `retry/2`, `run/3` | Node claiming via status-conditional update; per-node gates |
| 2.6 | `Engine.Driver` and `Engine.Host`, with pattern-declared driver events | `examples/hello_agent` demonstrates both the manual loop and the driver, as it does today |
| 2.7 | `Patterns.Pattern` behaviour and registry, Chain as the only implementation | Chain passes the phase 1.5 suite, including the three characterisation diffs |
| 2.8 | Delete `Chains.Runner`, `Chains.Driver`, `Chains.Host` | The two known bugs are fixed in the engine and the 1.5.1 tests go green |
| 2.9 | Composition screens; the four chain LiveViews delegate their editor to the pattern module | Screens render a chain identically to today |
| 2.10 | Node-path assertion kinds | A composition can be tested for the path it took, not only its final text |

**Risk:** highest of any phase. The mitigations are Spike A's answers in hand
before 2.5, and the characterisation tests from 1.5.3 as the definition of "the
chain still works."

---

## Phase 3 — Split the packages (~5 work items, sessions)

Mechanical once 1 and 2 are done, and it fails loudly if they were not.

1. `atelier_spec` out of the bottom: `Definition`, `Composition`, the `Pattern`
   behaviour, `Actor`, `Subject`, `Assertion`, diffs, canonical hashing.
2. `atelier_web` off the side.
3. `atelier_sagents` off the other side.
4. `atelier_test` for the helper kit and stub runtimes.
5. `Atelier.Ports` becomes a real namespace; the boundary test becomes a
   cross-package check; the prose in `Atelier.API` that miscounts its own
   behaviours is replaced by something generated from the module list.

**One repository, four `mix.exs` files.** Revisit only if a third party starts
writing adapters. **Done when** a scratch app depends on `atelier` alone,
resolves a definition and runs it with a stub runtime, with no Phoenix in
`mix.lock`.

---

## Phase 4 — The LangChain-Elixir adapter (~1 week)

Before the pattern library and before any release.

It need not be complete. It needs to run one agent turn, bind tools, and produce
a trace in the phase 1.2 format. **Done when** the same composition runs end to
end under both adapters and produces comparable runs and traces.

Expect this to send you back to phase 1 or 3 for a day or two. That is the phase
doing its job. Note again the blind spot Spike B exists to cover: because this
adapter shares LangChain's message structs, a green result here is *not* proof
the trace format is framework-neutral. The paper check against a
provider-direct adapter is what gives that confidence.

---

## Phase 5 — Four patterns (~4 work items plus editors)

Additive, on a stable engine and a frozen schema.

| Order | Pattern | Proves |
|---|---|---|
| 1 | Graph | the engine's native form; mostly an editor |
| 2 | Router | conditional out-edges |
| 3 | Parallel + judge | fan-out and join, in a real pattern |
| 4 | Chain | already done in phase 2, re-expressed as a preset if useful |

Reflection, supervisor, plan-and-execute, hierarchical, swarm and
supervisor-with-specialists are **post-release** and need no schema change. That
is the point of the ordering: once the engine holds, patterns are additive work
that cannot break an existing host.

**Done when** each pattern has a round-trip test — author, publish, run, trace,
diff — and at least one path assertion.

---

## Phase 6 — Rehabilitation, host, release (~10 work items, mostly sessions)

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
0  prove the model .............. yours
1  neutralise core .............. blocks 2, 3      → tag v0.3.0, host updated, then dark
1.5 harden chain tests .......... blocks 2
2  compositions + engine ........ blocks 4, 5      → the long pole
3  split packages ............... blocks 4
4  LangChain-Elixir adapter ..... may send you back to 1 or 3
5  four patterns
6  rehab + host + release
```

The critical path is 0 → 1 → 1.5 → 2 → 3 → 4 → 5 → 6, and phase 2 dominates it.
Nothing here parallelises, since there is one of you; the agent sessions
compress the width of each phase rather than letting phases overlap.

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
- **`examples/hello_agent` updates in the same commit** as any change to what a
  host writes, and keeps showing both the manual loop and the driver. That
  pairing is the documentation for the execution seams, and it is also the only
  host that stays alive while ai_teammate is dark — so treat it as the canary.
- **`AUDIT.md` gets updated as findings are fixed**, not left to describe a
  codebase that no longer exists.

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

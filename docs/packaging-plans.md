# Packaging and architecture, revised for where Atelier is going

*Supersedes the four-plan version. Written against `bb61ba7`, with two stated
futures: every known agent design pattern, and more runtimes than Sagents.*

Those two futures change the answer, because each one breaks an assumption the
current structure is built on. Nothing has shipped, so the cost of fixing this
is one coordinated effort. The cost of not fixing it compounds from the first
release onward.

---

## 1. What the two futures break

### Chains stop being a concept and become an instance

`Chain` is currently a peer of `Agent`: its own tables, its own context, its own
four web screens, its own branch in every polymorphic `subject` column, its own
columns on `runs` and `traces`. If chains are one of a dozen patterns, every one
of those places is wrong — not stylistically, but factually, because the shape
they encode is *linear*.

Concretely, the linearity is baked into the database:

| Column | Assumes | Breaks on |
|---|---|---|
| `runs.step_position` (integer) | a step has one position in a line | a graph node, a loop that revisits a node |
| `runs.seq` | steps happen in order | parallel fan-out |
| `runs.parent_run_id` | one parent | a join node with two predecessors |
| `traces.step_position`, `step_name` | same | same |
| `traces.chain_run_id` | the composition is a chain | any other pattern |
| `chain_versions.steps` (ordered array) | a list *is* the topology | nodes and edges |
| `subject = "agent" \| "tool" \| "chain"` | three kinds of thing | N patterns |

ReAct revisits one node many times. Parallel-and-judge has one node with three
predecessors. Swarm decides its next node at runtime. None of them fit an
integer position in an ordered array.

### Framework knowledge is spread through the core

`Sagents` is referenced in 13 modules outside the adapter; `LangChain` in 9 —
including `Traces.Serializer` (converts LangChain structs), `Traces.Timeline`,
`Middleware.Observability`, `Providers`, `Tool`, `Bundle.Snapshot`, and
`Web.Testing.Messages`. `Definition` carries a `middleware` list, which is a
Sagents/LangChain concept that an OpenAI Assistants or LangGraph adapter has no
equivalent for.

The current escape hatch — optional deps plus `Code.ensure_loaded?` guards —
works for one framework. It does not work for six: you cannot make a library
optionally depend on every agent framework in the ecosystem and guard each one.

---

## 2. Three decisions to make before moving any code

These are architecture questions, not packaging questions, but the packaging
follows from them. My recommendation for each is stated, but they are yours to
settle.

### Decision 1 — Who runs the orchestration?

**Option A (recommended): Atelier owns it.** The `Runtime` behaviour's job
shrinks to *"run one agent turn and tell me what happened."* Every multi-agent
pattern is Atelier's own control flow, on top of that one primitive. This is
already how chains work — `Chains.Runner` drives, `Runtime.Sagents` executes a
step — so it is a formalisation, not a rewrite.

Cost is linear: `patterns + frameworks`. Gate, retry, verify, repair, tracing
and the run record are implemented once and work for every pattern on every
framework.

**Option B: delegate to the framework.** LangGraph runs the graph; Atelier
stores the spec and reads the result. Cost is multiplicative,
`patterns × frameworks`, and you lose per-step review, per-step runs, and
per-step traces — which is most of Atelier's value.

Keep an escape hatch for B (`execution: :native` on a composition, for a team
that has already built a LangGraph app), but make A the default and the thing
everything else assumes.

### Decision 2 — One engine, or one runner per pattern?

**Recommendation: one engine, patterns as templates over it.**

Write a single execution engine over a dynamic graph: nodes, edges, edge
conditions, shared state, and a routing hook that can choose the next node at
runtime. Then:

| Pattern | Expressed as |
|---|---|
| Chain / pipeline | linear nodes, unconditional edges |
| Graph | the engine's native form |
| Router | one node with conditional out-edges |
| Parallel + judge | fan-out edges, a join node |
| Reflection | a node, a critic node, a conditional edge back |
| Plan-and-execute | planner node emitting a dynamic subgraph |
| Supervisor / foreman | one node whose routing hook picks the next specialist |
| Hierarchical | a node whose body is another composition |
| Handoff / swarm | every node's routing hook may name any peer |
| ReAct | see Decision 3 |

Twelve runners means twelve implementations of gating, retry, and attempt
bookkeeping. The existing single runner already has two bugs in exactly that
area (one-shot gate approval, vanishing errored attempts — `AUDIT.md` §4.2).
Multiplying that by twelve is the worst outcome available.

What patterns then *are*, as code: a validator (is this topology legal for this
pattern), a normaliser (turn the pattern's friendly spec into engine nodes and
edges), a differ (what changed, in the pattern's own vocabulary), and an editor
component. That is a behaviour with four callbacks, registered in config —
exactly the shape `Atelier.Tool` already has and which is proven in this
codebase.

### Decision 3 — Where is the line between a definition and a composition?

ReAct and self-reflection are loops around *one* agent. Most frameworks already
do the tool-calling loop natively, so "ReAct" may be a runtime capability rather
than an Atelier-orchestrated pattern.

**Recommendation:** a composition of one node is still a composition. Treat
single-agent loops uniformly — a reflection composition has an agent node and a
critic node, and a ReAct composition is one node with `max_turns` and a tool
loop the runtime performs. Resist adding a second, parallel mechanism for
"patterns that only involve one agent"; that is how you end up with two gate
implementations again.

---

## 3. The target architecture

### Packages

| Package | Holds | Depends on |
|---|---|---|
| `atelier_spec` | The framework-neutral specification and its values: `Definition`, `Composition`, `Pattern` behaviour, `Actor`, `Subject`, `Assertion`, diffs, canonical hashing. Pure functions, no Ecto, no Phoenix, no agent framework. | `jason` |
| `atelier` | The control plane: persistence, versioning, drafts, review, publish, resolver, runs, suites, fixtures, traces, bundles, transfer, migrations — plus the execution engine and the built-in patterns. | `atelier_spec`, `ecto_sql`, `phoenix_pubsub` |
| `atelier_web` | The builder: router macro, LiveViews, controllers, layouts, the assistant. | `atelier`, `phoenix`, `phoenix_live_view` |
| `atelier_sagents` | Runtime adapter: agent construction, middleware mapping, LangChain message serialisation, capture. | `atelier`, `sagents`, `langchain` |
| `atelier_<other>` | One package per additional framework, same shape. | `atelier`, that framework |
| `atelier_test` | The host-facing helper kit and stub runtimes. | `atelier` |

`atelier_spec` is the important addition since the last version of this
document. With multiple runtimes, something has to define what a definition *is*
in a way that no framework owns, and that thing must be importable by an adapter
without dragging in the database. It is also what a future non-Elixir consumer
would port.

### Namespaces inside `atelier`

```
Atelier.Definitions      agents + versions (context owns its schemas)
Atelier.Compositions     compositions + versions, replacing Chains
Atelier.Patterns         the registry + built-ins
  .Pattern               behaviour: validate, normalise, diff, editor
  .Chain .Graph .Router .Supervisor .Reflection .Swarm ...
Atelier.Engine           the one executor
  .Run                   a composition run
  .Node                  one node execution
  .Router                dynamic next-node resolution
  .Gate .Retry .Verify   shared step semantics, implemented once
Atelier.Review           was ChangeRequests, + .Blockers extracted
Atelier.Publish .Activations .Resolver
Atelier.Runs .Request
Atelier.Suites           was Tests — collision with Atelier.Test gone
Atelier.Fixtures
Atelier.Tools.* .Middleware.*
Atelier.Traces.*  .Correlation.*  .Observability
Atelier.Bundle.*  .Transfer.*  .Migration
Atelier.Ports            every behaviour a host or adapter implements
```

`Atelier.Ports` earns its place now in a way it did not before. With one runtime
it was documentation; with six adapters and pluggable patterns it is the
contract those packages are written against, and having it be a namespace rather
than a prose list in `Atelier.API` means the compiler enforces the inventory.

---

## 4. The execution seams

The chain design already gets something right that the rest of this plan must
not lose: a host can run a composition at four different levels of involvement,
on two independent axes. Generalising to N patterns means generalising all four,
not collapsing them.

### What exists today

**Axis A — who runs the loop.**

1. `Chains.Runner.run/3` — one call, runs to the end or to the first gate.
2. `Chains.Runner.start/3` + `advance/2` — the host writes the loop and decides
   what a gate or a failure means.
3. `Chains.Driver` — Atelier writes the loop (`drive/3`); the host implements
   the decisions. `chain_run/1` is required; `reload/1`, `approved?/1`,
   `approver/1`, `on_gate/2`, `on_done/1`, `on_failed/3` are optional, and `use`
   supplies defaults.

**Axis B — what the host injects per step**, orthogonal to all three:
`Chains.Host` with `step_context/2`, `build_opts/2`, `verify/3`, `on_step/4`,
`verifications/0`, registered through `config :atelier, chain_host:`.

`atelier_examples` shows the split on purpose: one chain, two projects,
`story_by_hand` hand-looped and `story_driver` driven.

### What it becomes

| Today | Under the engine |
|---|---|
| `Runner.run/3` | `Engine.run/3`, plus a required iteration budget for loop patterns |
| `Runner.start/3` + `advance/2` | `Engine.start/3`, `Engine.ready/1`, `Engine.advance/2` and `advance/3` |
| `Chains.Driver` | `Engine.Driver` — one behaviour for every pattern |
| `Chains.Host` | `Engine.Host` — `node_context/2`, `build_opts/2`, `verify/3`, `on_node/4` |

Three shapes have to change, and each change fixes something.

**`advance` can no longer mean "the next step."** A graph may have three nodes
ready at once; a swarm chooses its successor at runtime. The primitive becomes a
ready set:

```elixir
{:ok, run} = Engine.start(composition, input)

case Engine.ready(run) do
  []      -> :done
  [node]  -> Engine.advance(run, node)          # a chain always lands here
  nodes   -> Enum.each(nodes, &enqueue_job/1)   # your queue, your concurrency
end
```

For a chain the ready set is always zero or one, so hand-written chain loops
read as they do now.

**Gates become per-node.** `Driver.approved?/1` takes only the run, which is
exactly the one-shot approval bug in `AUDIT.md` §4.2 — a second gated step opens
on the first approval. It becomes `approved?(run, node)`.

**Node claiming becomes mandatory.** `advance/2` today re-reads the run and
writes unconditionally, so two drivers can execute one step twice. Under fan-out
that stops being a rare race and becomes the normal case, so the engine must
claim a node with a status-conditional update before running it. That is what
makes the manual path safe to spread across job workers on separate machines —
which is the main reason to drive manually at all. The shipped driver cannot
know about your job queue; the ready-set API exists so it does not have to.

### The line that settles every "can the host…" question

> The host supplies inputs and side effects. The pattern supplies control flow.
> The engine supplies mechanics.

So a host may observe routing through an `on_route(run, from, to)` event but may
not override it. If a supervisor's choice of specialist were host-overridable,
the versioned composition would no longer determine behaviour, and "which
combination did we ship" is the question the entire review and publish story
exists to answer. A host that wants different routing writes a pattern.

The same line answers whether the engine itself should be swappable: no. The
engine is what guarantees every pattern produces comparable runs, traces and
gate semantics; a replaceable engine forks that guarantee once per pattern. The
escape hatch for a team that wants its framework to own execution is
`execution: :native` on the composition, where Atelier stores and reviews the
spec without claiming to have run it step by step.

### What a host writes, by commitment

- **Nothing** — call `Engine.run/3` and read the result.
- **`Engine.Host`** — per-node context, options, verifications, side effects.
  Most hosts stop here; this is where the infra-build chain lives today.
- **`Engine.Driver`** — own the loop's decisions, keep Atelier's loop.
- **`Atelier.Patterns.Pattern`** — own the control flow. New, and the reason
  "every known pattern" is tractable: a host's supervisor-with-specialists is
  the same kind of artifact as the built-in chain.

One addition with no equivalent today: a pattern may declare its own driver
events, so a swarm emits `on_handoff` and a reflection loop `on_critique`
without a single universal behaviour accumulating every pattern's vocabulary.

## 5. Schema changes that must land before any release

These are the changes that are nearly free today and very expensive later,
because they alter tables a host's production data will live in.

**Rename the concept.** `atelier_chains` → `atelier_compositions`,
`atelier_chain_versions` → `atelier_composition_versions`, with a `pattern`
column (`"chain"`, `"graph"`, `"supervisor"`, …) and a `topology` jsonb replacing
the ordered `steps` array. A chain's topology is a linear graph; the pattern
module renders it back as a step list for the editor.

**Make the run record a graph, not a line.** On `atelier_runs`: replace
`step_position` with `node_id` (string, stable within a composition version) and
`iteration` (integer, for loops); keep `parent_run_id` for the composition run
but add a `predecessor_run_ids` array so a join node can name both its inputs.
`seq` stays as a monotonic ordering within the composition run, which remains
meaningful even when execution is parallel.

**Same on `atelier_traces`:** `chain_run_id` → `composition_run_id`,
`step_position` → `node_id` + `iteration`, `step_name` → `node_label`.

**Widen the subject.** `subject` becomes `"agent" | "tool" | "composition"`, and
`chain_id` becomes `composition_id`. Three values, not one per pattern — the
pattern lives on the composition, not on everything that points at one.

**Keep `Definition` neutral — which it already nearly is.** Prompt, model,
tools, output schema, context variables and `max_turns` are portable as they
stand. So, on inspection, is `middleware`: an entry is a name and a config map,
and turning that name into a module is the adapter's job through
`c:Atelier.Runtime.middleware_catalog/0`. An adapter whose framework has no
middleware declares an empty catalog, and the publish gate then refuses a
definition that names any — which is the right answer, not a gap.

An `extensions` map keyed by adapter, for settings with no neutral meaning at
all, is **deferred until an adapter actually needs one**. Adding a jsonb column
later is a small migration; designing an escape hatch against a guess is not.

**Assertions need path claims.** With routing and supervision, "did it reach the
right specialist" is the assertion that matters, and today's assertion kinds are
all about final text. Add node-path assertion kinds while the format is still
unversioned in the wild.

---

## 6. Revised sequencing

The previous ordering said cosmetics first. That is now wrong: renaming
`Schema.Chain` to `Chains.Chain` is wasted work when `Chains` is about to become
`Compositions`. Data model first, then boundaries, then names.

**Phase 1 — Decide.** Settle the three decisions in §2, written down. Everything
below assumes A, one engine, and compositions-of-one.

**Phase 2 — Neutralise the core.** Strip `Sagents` and `LangChain` out of the 13
and 9 modules that currently name them. This is the prerequisite for everything:
`Traces.Serializer` becomes an adapter concern behind a neutral message shape,
`Middleware.Observability` moves to the adapter, `Providers` keeps only the
table and hands construction to the adapter, and `Definition.middleware` becomes
`extensions`. Extract the four domain helpers out of `Web.Testing.*` while you
are here — same blocker, same fix.

**Phase 3 — Generalise the model.** Compositions, patterns, the engine, and the
schema changes in §4, with `Chain` reimplemented as the first pattern on the new
engine. Delete `Chains.Runner` in favour of `Engine`, and fix the two known
runner bugs once, in the engine, rather than porting them.

**Phase 4 — Split the packages.** `atelier_spec` out of the bottom,
`atelier_web` and `atelier_sagents` off the sides. At this point the split is
mechanical, because phases 2 and 3 removed the reasons it would fail.

**Phase 5 — Second adapter.** Write one more runtime adapter, even a thin one,
before the first release. Nothing else will prove the seam is in the right
place, and finding out after release is the expensive version.

**Phase 6 — The rest of the patterns.** Router, supervisor, reflection, swarm,
parallel-and-judge as pattern modules on the engine. This is additive work that
does not touch the schema, which is the point of doing phases 2 through 4 first.

**Phase 7 — Cosmetics.** `Tests` → `Suites`, schemas under their contexts,
`Export` into `Bundle`, the observability consolidation. Genuinely cheap, and
better done when nothing else is in flight.

---

## 7. What this replaces from the previous document

| Previous advice | Status |
|---|---|
| Plan A (context-owned schemas) first | **Demoted to last.** Correct, but it renames things whose meaning is about to change. |
| Plan C (three packages) second | **Kept and expanded** to five-plus packages, with `atelier_spec` added at the bottom. |
| Plan B (ports/adapters) "steal the insight, skip the plan" | **Reversed.** `Atelier.Ports` should be real, because the adapter surface is about to carry six implementations. |
| Plan D (vertical slices) "a trap" | **Still a trap**, more so: patterns need to be pluggable packages, and slices would scatter the engine across them. |
| "Extract the Web.Testing helpers first" | **Still first**, now for a bigger reason — it blocks the package split *and* the core neutralisation. |

The one thing I would not do: start on the pattern library before phases 2 and
3. Adding graph and supervisor on top of the current chain-shaped schema would
produce the twelve-runner outcome, and every one of those runners would then be
carrying production data.

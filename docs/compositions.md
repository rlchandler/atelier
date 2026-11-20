# Compositions

A composition is an arrangement of agents, versioned as one thing. A chain is
the arrangement that is a line: node 2 reads what node 1 answered, node 3 can
pause for a person, node 4 can be checked and sent back to node 2 to try again.
A graph is any other shape — a fan-out and a judge, a router, a supervisor and
its specialists, a reflection loop.

Everything about the arrangement — which agents, related how, at which
versions, with which hand-offs — is data the builder versions, and it reaches
production the same way an agent's prompt does: a draft, a change request,
somebody else's approval.

One engine runs all of it. The module production drives a composition through
is the module a composition test drives it through, so a green test is evidence
about the thing that runs rather than about a resemblance to it.

- [What a composition is made of](#what-a-composition-is-made-of)
- [Patterns](#patterns)
- [A node, key by key](#a-node-key-by-key)
- [Shared state](#shared-state)
- [Running one](#running-one)
- [What the host supplies](#what-the-host-supplies)
- [Editing a composition](#editing-a-composition)
- [Testing a composition](#testing-a-composition)
- [Reading a run afterwards](#reading-a-run-afterwards)

## What a composition is made of

Three records, in the same shape agents use:

| Record | What it holds |
|---|---|
| `Atelier.Schema.Composition` | the key, name, pattern, which version is live, which draft is open |
| `Atelier.Schema.CompositionVersion` | one frozen arrangement: the topology, what the run must supply, a content hash, a status |
| `Atelier.Schema.Run` | one execution, with a run per node attempt hung off it |

A version is immutable once published. Each of its nodes **pins an agent
version**, so the version answers "what did we actually ship" rather than "what
would run if every agent were current". Publishing a node's agent does not
change a published composition; republishing the composition does.

Authoring one takes the pattern's own form, and the pattern turns it into the
topology the engine runs:

```elixir
{:ok, composition, version} =
  Atelier.create_composition("infra_build", "chain", [
    %{"label" => "Generate Infrastructure List",
      "agent_key" => "infra_build:generate-infrastructure-list"},
    %{"label" => "Terraform Generator",
      "agent_key" => "infra_build:terraform-generator",
      "verify" => "terraform", "repair" => %{"max" => 3}},
    %{"label" => "Run Plan",
      "agent_key" => "infra_build:run-plan",
      "gate" => "approval", "verify" => "plan"}
  ], name: "Infrastructure build", status: "published")

{:ok, _} = Atelier.activate_composition_version(composition, version)
```

The agents have to exist first: creating a version pins each node to the agent
version live at that moment, and there is nothing to pin to otherwise. A node
that should follow its agent's live version says `"follow_live" => true`
instead, and is resolved fresh on every run.

For a database that already has its agents and compositions, the other way in
is a **bundle** — the file `mix atelier.snapshot` writes, carrying a
`compositions` section as JSON:

```elixir
def up, do: Atelier.Migration.import_bundle("priv/repo/seeds/agents.json")
def down, do: Atelier.Migration.remove_bundle("priv/repo/seeds/agents.json")
```

Import is idempotent: a composition this database already has is skipped rather
than given a second version saying the same thing. After that it is this
database's, edited in the builder and published through a change request; a
later import leaves it alone.

Reading them back:

```elixir
Atelier.compositions()                      # every composition
Atelier.composition("infra_build")          # one, or nil
Atelier.composition_version("infra_build")  # the live version
Atelier.composition_versions(composition)   # its history
```

To take one out again — to move it to another environment, or hand it to
somebody — `mix atelier.snapshot --composition infra_build --out infra.json`.
It brings the agents its nodes name, at the version each node pinned rather
than whatever is live now, because a composition that travels with its agents'
current prompts is not the composition that was running. The pins come out as
`1`, which is the version an import writes; `--no-agents` takes the arrangement
alone, for a target you know already has them.

When a node's agent has moved and you want the composition to catch up, that is
a republish rather than an edit:

```elixir
def up do
  Atelier.Migration.update_definitions([...], changelog: "Prompts tightened")
  Atelier.Migration.repin_compositions(["infra_build"], changelog: "Prompts tightened")
end
```

A host whose prompts change only through migrations can have its compositions
follow their agents instead, so each `update_definitions/2` takes effect with
no re-pin to forget. Republish them once with every node following live; a
plain re-pin afterwards keeps them following:

```elixir
Atelier.Migration.repin_compositions(["infra_build"], follow_live: true)
```

## Patterns

A pattern decides which shapes are legal and what the author writes. The engine
does not know which pattern it is running; it sees nodes and edges.

```elixir
Atelier.patterns()   #=> ["chain", "graph", "parallel_judge", "router"]
```

| Pattern | The shape | Authored as |
|---|---|---|
| `chain` | agents in a line | a list of steps |
| `router` | one agent decides, the run takes one road | a decision node and its branches |
| `parallel_judge` | several answer at once, one picks | workers and a judge, optionally a brief |
| `graph` | anything the engine can run | nodes and edges |

Reach for `graph` last. A router written as a graph runs exactly the same and
tells a reviewer nothing about what it is; written as a router, the shape is
named and its own rules are checked.

Each pattern refuses what the universal topology rules cannot express:

- a **chain** is a line — at most one edge into a node, at most one out;
- a **router**'s decision writes exactly one key, has at most one default
  branch, and no branch reads another branch's output. That last one is the
  rule worth having: reading something a node writes is legal everywhere else,
  and here it means depending on a road that will not have been taken;
- a **parallel-and-judge** has at least two workers and a judge that reads
  *every* one of them. Reading less than you are given is fine everywhere else,
  and here it means a draft nobody judged;
- a **graph** has somewhere to start, no node connected to nothing, and no node
  that has edges in and still cannot be reached from where the run begins.

A shape that breaks a rule is refused when the version is created, not
discovered by a run.

### Routing

An edge may carry a condition, and that is how a router branches:

```elixir
%{
  "decide" => %{"agent_key" => "support:classify", "writes" => "route"},
  "branches" => [
    %{"when" => %{"equals" => "refund"}, "agent_key" => "support:refund"},
    %{"when" => %{"equals" => "bug"}, "agent_key" => "support:bug"},
    %{"otherwise" => true, "agent_key" => "support:general"}
  ]
}
```

Five forms and no expression language:

| Condition | Taken when |
|---|---|
| nothing | always |
| `%{"key" => k, "equals" => v}` | the value at `k` is `v` |
| `%{"key" => k, "in" => [..]}` | the value at `k` is any of them |
| `%{"key" => k, "matches" => re}` | the value at `k` matches |
| `%{"key" => k, "present" => true}` | something was written at `k` |
| `%{"otherwise" => true}` | no other branch out of that node was taken |

A condition is stored, versioned, reviewed, and run by a worker nobody is
watching. An expression language would make "what does this route on?" a
question you have to execute something to answer. `equals` and `in` compare
trimmed and case-insensitively, because the value came from a model.

### Branches nobody took are skipped, not pending

A node whose every incoming edge went unmatched is recorded as **skipped**, with
a reason, and everything downstream of it inherits that. This is what makes a
router's run finish rather than waiting forever on the road not taken.

```elixir
Atelier.Engine.skipped(run)
#=> %{"n_4f2a91" => "no branch into it was taken",
#     "n_88b3c2" => "a node before it was skipped"}
```

It is also what `node_not_run` asserts — see [Asserting the
path](#asserting-the-path).

### Writing one

A pattern implements `Atelier.Patterns.Pattern` — a name, a description,
`normalise/1` from the authored form to a topology, and `validate/1` over the
result. Optionally `diff/2` so a review reads in the pattern's own vocabulary,
`events/0` so a driver can be told about a handoff or a critique, and
`authored/1`, `edit/3` and `settings/0` so the builder can edit it.

```elixir
config :atelier, patterns: [MyApp.Patterns.Swarm]
```

A host entry under a shipped name replaces it, which is how a host changes what
`chain` means for its own compositions without forking the library.

## A node, key by key

A node is a plain map. `id`, `reads` and `writes` are filled in by the pattern
when it normalises, so a chain author never writes one.

```elixir
%{
  "id" => "n_4f2a91c0b7d31e88",
  "label" => "Run Plan",
  "agent_key" => "infra_build:run-plan",
  "agent_version" => 2,
  "reads" => ["step_3"],
  "writes" => ["step_4"],
  "gate" => "approval",
  "verify" => "plan",
  "repair" => %{"max" => 3},
  "prompt" => "Plan only the resources the estimate covered."
}
```

**The id is the identity and the label is not.** A run row, a trace and a diff
all refer to the id, so relabelling a node keeps its history. The label is what
a person reads and may change freely.

**`gate`** is `approval` or absent. A gated node does not run until the run
carries an approval for *that node*: approving one gate never opens another.

**`verify`** names a check the host implements. It runs after the node and can
fail it. The host says which names exist, so the editor can offer them and the
publish gate can refuse a name nothing implements.

**`repair`** is what happens when `verify` fails: `max` attempts. The failure
text is appended to the node's prompt, so a verification should say what to fix.
Without `repair`, a failed verification fails the run.

**`prompt`** is an instruction appended to what the node is handed, for a node
whose agent is general and whose job here is specific.

A node with nothing upstream is handed the run's own messages, because it is the
start of the run. A node with something upstream is handed that as text, under
the keys it was written to. In a chain the pattern derives this from the
position: the first step reads `messages`, the rest read everything written so
far, and `handoff: "last_message"` narrows one to the step immediately before.

An edge is `%{"from" => id, "to" => id, "when" => nil}`, where `when` is a
condition a routing pattern evaluates and `nil` means always.

## Shared state

A run carries one map. A node declares what it `reads` and what it `writes`;
the engine hands it only the keys it asked for and merges back only the keys it
promised. A node that writes something it did not declare fails the run rather
than quietly becoming the reason another node breaks.

Two nodes that can be ready at the same time may not declare the same write
key — they would race, and which won would depend on scheduling. Nodes in a
line may reuse a key freely, because they never run together. This is checked
when the version is created.

A node may read a key nothing upstream writes, as long as the run supplies it.
The version records those keys, so a later version of the same composition is
held to the same contract:

```elixir
Atelier.create_composition_version(composition, topology, supplied: ["workdir", "plan_json"])
```

## Running one

Four levels of involvement, and all four are supported deliberately.

### One call

Nothing to implement and no resuming: it runs to the end or to the first gate
and hands back the run.

```elixir
{:ok, run} =
  Atelier.run_composition(
    Atelier.composition_version("infra_build"),
    %{"messages" => [%{"role" => "user", "content" => "a Phoenix app"}], "workdir" => "/tmp/b"},
    mode: :stubbed
  )
```

`mode` is `:replay`, `:stubbed` or `:integration`, exactly as for an agent. A
host's own production run passes `trusted: true`, which is what tells the
library this is not a person at a screen and the tools are the ones production
executes. A fan-out runs concurrently, capped by `max_concurrency`.

Which agent framework actually runs each node is `config :atelier, runtime:` and
nothing the composition says. The same arrangement runs under any adapter, and
two shipped ones prove it — see `docs/trace-format-review.md` for how far that
goes.

### Driving the loop yourself

Here if you want the loop rather than the callbacks — a composition advanced
from a LiveView, or from your own job queue.

```elixir
version = Atelier.composition_version("infra_build")

{:ok, run} =
  Atelier.start_composition(version, %{"messages" => messages}, mode: :integration, trusted: true)

Atelier.ready_nodes(run)   # zero, one, or several: a fan-out is several

case Atelier.advance_composition(run) do
  {:advanced, run} -> # a node finished; go round again
  {:gated, run, node} -> # park it and ask somebody about node["label"]
  {:done, run} -> # nothing left
  {:failed, run, node, reason} -> # node["label"] failed with reason
end

{:ok, run} = Atelier.approve_node(run, node, actor)
{:ok, run} = Atelier.retry_composition(run)
```

A node's run row *is* its claim, taken against a unique index. Two drivers
holding the same run race to insert and exactly one wins, so the record of what
is done lives on the run rather than in whoever is driving: a run interrupted
at the third node resumes at the third node whether the builder, a job worker,
or your own loop picks it up.

### A driver

The loop is the library's; the decisions are yours. Implement
`Atelier.Engine.Driver`:

```elixir
defmodule MyApp.BuildDriver do
  use Atelier.Engine.Driver

  # The only required callback: nothing here knows how your rows relate to a run.
  @impl true
  def composition_run(build), do: {:ok, Atelier.run(build.run_id)}

  # A node may have taken minutes; the gate below should read a current row.
  @impl true
  def reload(build), do: MyApp.Builds.get!(build.id)

  # Per node, because a gate holds its own node.
  @impl true
  def approved?(_run, node), do: MyApp.Builds.approved?(node["id"])

  @impl true
  def approver(_run, _node), do: %{id: "someone"}

  @impl true
  def on_gate(_run, node), do: MyApp.Builds.awaiting(node["label"])

  @impl true
  def on_done(run), do: MyApp.Builds.complete(run)

  # :retry runs the node again; anything else stops with the reason.
  @impl true
  def on_failed(_run, _node, _reason), do: :retry
end

Atelier.Engine.Driver.drive(MyApp.BuildDriver, build)
```

Every callback except `composition_run/1` is optional, and the defaults are the
cautious reading: a gate nobody taught it about holds rather than opening, and
a failure stops rather than retrying forever.

`Atelier.Engine.Driver` and `Atelier.Engine.Host` divide at the node boundary.
The host is what happens *inside* a node. The driver is what happens *between*
them.

## What the host supplies

A composition runs without a host: the engine sequences nodes on its own, and a
host only adds what production needs around them, through
`Atelier.Engine.Host`. Every callback is optional, and configuring no host at
all is a supported way to run one.

```elixir
config :atelier, engine_host: MyApp.InfraBuild

defmodule MyApp.InfraBuild do
  @behaviour Atelier.Engine.Host

  # Values for the node's context variables, on top of what the state supplies.
  @impl true
  def node_context(run, _node) do
    %{"workdir" => MyApp.workdir(run), "plan_json" => MyApp.plan_json(run) || ""}
  end

  # Options for Atelier.Runtime.build/2: a model the host already built, tools
  # bound through its own registry, extra middleware, callbacks. Outside
  # :integration the engine drops a :tools override, so a test never binds a
  # real implementation.
  @impl true
  def build_opts(_run, node), do: [chat_model: MyApp.LLM.build(), tools: MyApp.tools_for(node)]

  # The check a node names in `verify`. {:error, text} fails the node, or
  # repairs it when the node declares `repair`; the text is appended to the
  # repair prompt, so it should say what to fix.
  @impl true
  def verify(run, _node, "terraform", _answer), do: MyApp.validate_terraform(run)

  # :started, :completed, :failed, :gated, :repairing, or an event the pattern
  # declared. Streaming, chat cards, audit rows hang off this.
  @impl true
  def on_node(event, run, node, payload), do: MyApp.record(event, run, node, payload)

  # What the editor offers, and what the publish gate checks a `verify` against.
  @impl true
  def verifications do
    [
      %{name: "terraform", description: "the HCL validates and every file was written"},
      %{name: "plan", description: "the plan node produced a usable OpenTofu plan"}
    ]
  end
end
```

The line to hold: a directive the model reads is part of the composition and
belongs in the definition or in `node_context/2`; a chat card is the host's and
belongs in `on_node/4`. Anything a builder test would need to be faithful goes
in the library's half.

**A host may not route.** It can watch where a run goes through `on_node/4`,
and it cannot decide it. If a supervisor's choice of specialist were
host-overridable the versioned composition would no longer determine behaviour,
and "which combination did we ship" is the question the whole review and
publish story exists to answer. A host that wants different routing writes a
pattern.

## Editing a composition

A composition's arrangement is production behaviour, so it takes the path an
agent's prompt takes. Nothing publishes directly: a draft version, a change
request, an approval that is not yours, then publish.

```elixir
# authored in the builder: no live version, and a version 1 draft
{:ok, composition, draft} =
  Atelier.author_composition(
    %{key: "release_notes", pattern: "chain",
      authored: [%{"agent_key" => "conversation", "label" => "Summarise"}]},
    actor
  )

# or a draft from what is live
{:ok, draft} = Atelier.open_composition_draft(composition, actor)

# edit the authored form through the pattern, which is what the draft screen does
authored = Atelier.composition_authored(draft)
edited = Atelier.Compositions.edit("chain", authored, :move, %{"position" => 2, "direction" => :up})
{:ok, draft} = Atelier.save_composition_draft(draft, edited, actor)

# then the gate everything goes through
{:ok, request} = Atelier.propose(composition, actor, %{title: "Approve before planning"})
{:ok, request} = Atelier.approve(request, someone_else)
{:ok, request} = Atelier.publish(request, actor)
```

The four operations a draft screen knows are `:add`, `:remove`, `:move` and
`:settings`, and the pattern decides what each one means for its shape. A
reordered chain keeps every node's id, so the run records, traces and
assertions written against a node survive being moved.

A draft can be discarded while nothing proposes it:

```elixir
{:ok, composition} = Atelier.discard_composition_draft(composition, actor)
```

Reviewing the change reads as words rather than as two topologies, because the
pattern says what changed in its own vocabulary:

```elixir
Atelier.review_diff(request)
#=> %{"identical" => false,
#     "changed" => ["the steps are now Outline → Draft → Review, and were Outline → Draft"],
#     "from" => [...], "to" => [...]}
```

Publishing freezes the version, makes it live, clears the draft, and invalidates
the resolver cache for every agent the nodes pin. The usual blockers apply, plus
two of the composition's own: a node whose agent version cannot be resolved, and
a `verify` the host does not offer.

## Testing a composition

A composition is a subject, like an agent and a tool, so it has the same three
screens and the same vocabulary: fixtures, test cases, runs.

```elixir
subject = Atelier.Subject.composition(composition)

# a fixture is the run's input: the first node's messages and the keys the
# topology says the run must supply
{:ok, fixture} =
  Atelier.create_fixture(subject, %{
    name: "a small Node app",
    input: %{
      "messages" => [%{"role" => "user", "content" => "Build me infrastructure"}],
      "context" => %{"workdir" => "/tmp/test", "plan_json" => "{}"}
    }
  })

# a case says what has to be true of the answer
{:ok, test_case} =
  Atelier.create_test_case(subject, %{
    name: "plans a database",
    fixture_id: fixture.id,
    assertions: [
      %{"tier" => "structural", "kind" => "node_completed", "config" => %{"name" => "Run Plan"}},
      %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "aws_db_instance"}}
    ]
  })

{:ok, test_run} = Atelier.run_suite(subject, Atelier.composition_version(composition.key))
```

### Asserting the path

A composition's answer is half of what it did; the route it took is the other
half, and for a router or a supervisor it is the more important half. Five
structural kinds are about the path:

| Kind | Config | What it claims |
|---|---|---|
| `node_completed` | `name` | this node ran and finished |
| `node_not_run` | `name` | this node never ran |
| `node_before` | `first`, `then` | one node finished before another |
| `path_was` | `nodes` | the exact route, in order |
| `node_attempts_at_most` | `name`, `max` | it did not repair more than this |

`node_not_run` is the one a router is for: a branch that was skipped never ran,
and asserting that the escalation branch stayed shut is half of what a routing
test is about. A fan-out wants `node_before` rather than `path_was`, because two
branches that run at once have no order between them and pinning one would be
asserting a scheduling accident.

```elixir
assertions: [
  %{"tier" => "structural", "kind" => "node_before",
    "config" => %{"first" => "Cost Estimator", "then" => "Run Plan"}},
  %{"tier" => "structural", "kind" => "node_not_run",
    "config" => %{"name" => "Escalate to a human"}},
  %{"tier" => "structural", "kind" => "node_attempts_at_most",
    "config" => %{"name" => "Terraform Generator", "max" => 1}}
]
```

A node is named by its label, resolved through the version the run was started
from. `node_before` is what a fan-out needs, because two branches that run at
once have no order between them and `path_was` would be asserting a scheduling
accident.

A composition case runs the whole composition and approves its gates as it
goes: the suite is the person who would have approved, and a suite that parked
at a gate would never report. Tools are stubbed unless the run asks for
`:integration`, so a composition test exercises the production code path
without touching anything real.

## Reading a run afterwards

Each node's turns are captured as a trace, and each trace records the
composition run and node that produced it, so a run reads node by node:

```elixir
{:ok, run} = Atelier.run_composition(version, input, mode: :stubbed)

Atelier.node_runs(run)                      # one run per node attempt, in order
Atelier.composition_run_traces(run.id)      # the traces those nodes produced
Atelier.composition_runs(status: "error")   # every composition run that failed
```

What the run itself records:

- `execution["state"]` — the shared map, as it ended up.
- `execution["completed"]` — node id to the iteration that completed it.
- `execution["log"]` — every completion in order, which is the path the run took.
- `execution["approved"]` — the nodes whose gates were approved.
- `response` — the last node's answer.

A node run names the nodes that fed it in `predecessor_run_ids`, so a join
records both of its inputs rather than implying an order it did not have.

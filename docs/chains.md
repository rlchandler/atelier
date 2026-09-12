# Chains

A chain is an ordered pipeline of agents. Step 2 reads what step 1 answered,
step 3 can pause for a person, step 4 can be checked and sent back to step 2 to
try again. Everything about that arrangement — which agents, in what order, at
which versions, with which hand-offs — is data the builder versions, and it
reaches production the same way an agent's prompt does: a draft, a change
request, somebody else's approval.

One runner runs it. The module production drives a chain through is the module
a chain test in the builder drives it through, so a green test is evidence
about the thing that runs rather than about a resemblance to it.

- [What a chain is made of](#what-a-chain-is-made-of)
- [A step, key by key](#a-step-key-by-key)
- [Running one](#running-one)
- [What the host supplies](#what-the-host-supplies)
- [Editing a chain](#editing-a-chain)
- [Testing a chain](#testing-a-chain)
- [Reading a run afterwards](#reading-a-run-afterwards)

## What a chain is made of

Three records, in the same shape agents use:

| Record | What it holds |
|---|---|
| `Atelier.Schema.Chain` | the key, name, description, which version is live, which draft is open |
| `Atelier.Schema.ChainVersion` | one frozen arrangement: the steps, a content hash, a status |
| `Atelier.Schema.Run` | one execution, with a run per step attempt hung off it |

A chain version is immutable once published. Each of its steps **pins an agent
version**, so the version answers "what did we actually ship" rather than "what
would run if every step were current". Publishing a step's agent does not change
a published chain; republishing the chain does.

A chain gets into a database the same way agents do: a migration. Write it out
in the migration itself, after the agents its steps name — a step pins an agent
version, and there is nothing to pin to otherwise.

```elixir
defmodule MyApp.Repo.Migrations.ImportInfraBuild do
  use Ecto.Migration

  alias Atelier.Migration
  alias Atelier.Migration.ChainBuilder

  def up do
    infra_build =
      ChainBuilder.new()
      |> ChainBuilder.key("infra_build")
      |> ChainBuilder.name("Infrastructure build")
      |> ChainBuilder.description("Requirements in, planned infrastructure out.")
      |> ChainBuilder.add_step(
           name: "Generate Infrastructure List",
           agent_key: "infra_build:generate-infrastructure-list")
      |> ChainBuilder.add_step(
           name: "Terraform Generator",
           agent_key: "infra_build:terraform-generator",
           verify: "terraform", repair: %{max: 3}, context: ["workdir"])
      |> ChainBuilder.add_step(
           name: "Cost Estimator",
           agent_key: "infra_build:cost-estimator",
           context: ["workdir"])
      |> ChainBuilder.add_step(
           name: "Run Plan",
           agent_key: "infra_build:run-plan",
           gate: :approval, verify: "plan",
           repair: %{max: 3, step: "Terraform Generator"}, context: ["workdir"])
      |> ChainBuilder.add_step(
           name: "Ensure Data Safety",
           agent_key: "infra_build:ensure-data-safety",
           context: ["plan_json"])
      |> ChainBuilder.build()

    Migration.import_chains([infra_build])
  end

  def down, do: Migration.remove_chains(["infra_build"])
end
```

`build/1` returns a plain map, so `import_chains/2` takes maps written out
directly too — the builder is a front door, not a format:

```elixir
Atelier.Migration.import_chains([
  %{key: "infra_build", name: "Infrastructure build",
    steps: [
      %{name: "Generate List", agent_key: "infra_build:generate"},
      %{name: "Run Plan", agent_key: "infra_build:run-plan", gate: :approval}
    ]}
])
```

Both doors run through `ChainBuilder`, so a map gets the same checks.

`position` comes from the order you wrote the steps in, and `agent_version`
defaults to `1` — the version an import writes. A step that should follow its
agent's live version says `follow_live: true` instead.

Three classes of mistake are caught rather than stored. `add_step/2` raises on
an option it does not know and on two steps with one name — `verfy: "plan"` is
a step with no verification and no complaint, found when a build ships
something nobody checked, and a repeated name makes `repair`'s `step:`
ambiguous about which it means. `build/1` raises on a chain with no key or no
steps. `import_chains/2` raises on a step naming an agent the database does not
have, which would otherwise import cleanly and fail on its first run.

It is plain functions over a struct rather than a macro because a chain is
sometimes not written out — it comes from configuration, or from a list you are
folding over, and a macro cannot build one at runtime:

```elixir
Enum.reduce(steps, ChainBuilder.new() |> ChainBuilder.key("infra_build"), fn step, chain ->
  ChainBuilder.add_step(chain, name: step.name, agent_key: step.agent_key)
end)
|> ChainBuilder.build()
```

It lives under `Atelier.Migration` because that is the only place it is for.
A chain that already exists is edited on its own page and published through a
change request; nothing here has a second job at runtime.

For a database that already has its agents and chains, the other way in is a
**bundle** — the file `mix atelier.snapshot` writes, carrying the same `chains`
section as JSON:

```elixir
def up, do: Atelier.Migration.import_bundle("priv/repo/seeds/agents.json")
def down, do: Atelier.Migration.remove_bundle("priv/repo/seeds/agents.json")
```

Both write the same rows. Choose by where the chain is coming from: a bundle
when it already exists somewhere, the maps above when you are writing it for the
first time.

After that the chain is this database's: edited in the builder, published
through a change request. A later import leaves it alone.

Reading them back:

```elixir
Atelier.chains()                    # every chain
Atelier.chain("infra_build")        # one, or nil
Atelier.chain_version("infra_build")   # the live version
Atelier.chain_versions(chain)          # its history
```

Import is idempotent: a chain this database already has is skipped rather than
given a second version saying the same thing.

To take one out again — to move it to another environment, or hand it to
somebody — `mix atelier.snapshot --chain infra_build --out chain.json`. It
brings the agents its steps name, at the version each step pinned rather than
whatever is live now, because a chain that travels with its agents' current
prompts is not the chain that was running. The pins come out as `1`, which is
the version an import writes; `--no-agents` takes the arrangement alone, for a
target you know already has them.

A step written in the builder gets its `agent_version` filled in at save time
from the agent's live version, unless the step asks to follow live:

```elixir
%{"agent_key" => "infra_build:run-plan", "follow_live" => true}
# stored as "agent_version" => nil, and resolved fresh on every run
```

## A step, key by key

A step is a plain map. Only `agent_key` is required; `position` is assigned for
you and always runs 1..n with no gaps.

```elixir
%{
  "position" => 4,
  "name" => "Run Plan",
  "agent_key" => "infra_build:run-plan",
  "agent_version" => 2,
  "handoff" => "accumulate",
  "gate" => "approval",
  "verify" => "plan",
  "repair" => %{"max" => 3, "step" => "Terraform Generator"},
  "context" => ["workdir"]
}
```

**`handoff`** decides the step's user turn.

| Value | The step is asked |
|---|---|
| `accumulate` (default) | the chain's input, every prior step's output under its name, and a task line |
| `last_message` | the previous step's answer, alone |

**`gate`** is `approval` or absent. A gated step does not run until the chain run
carries an approval, and the runner hands control back so whoever is driving can
park the run and ask somebody.

**`verify`** names a check the host implements. It runs after the step and can
fail it. The host says which names exist, so the builder can offer them and the
publish gate can refuse a name nothing implements:

```elixir
@impl Atelier.Chains.Host
def verifications do
  [
    %{name: "terraform", description: "the HCL validates and every file was written"},
    %{name: "plan", description: "the plan step produced a usable OpenTofu plan"}
  ]
end
```

**`repair`** is what happens when `verify` fails: `max` attempts, optionally
routed through another step by name. The failure text is appended to that step's
prompt, so a verification should say what to fix. Without `repair`, a failed
verification fails the run.

**`context`** lists the variable names the step's prompt reads as `{{name}}`.
The values come from the fixture and from the host's `step_context/2`.

Steps are validated on write, not on the run: positions must be contiguous,
every step must name an agent, `handoff` and `gate` must be values the runner
knows, and a `repair` naming a step the chain does not have is refused. A chain
runs in a worker nobody is watching, so a typo should fail the publish.

## Running one

In production, you implement `Atelier.Chains.Driver` and it runs the chain.
The loop — advance until something stops you, park at a gate, approve and carry
on when a person already said yes, reopen the run so a retry resumes at the
failed step — is the library's. What is left is the decisions:

```elixir
defmodule MyApp.BuildDriver do
  use Atelier.Chains.Driver

  # The only required callback: nothing here knows how your rows relate to a
  # chain run.
  @impl true
  def chain_run(build), do: MyApp.Builds.chain_run_for(build)

  # A step may have taken minutes; the gate below should read a current row.
  @impl true
  def reload(build), do: MyApp.Builds.get!(build.id)

  @impl true
  def approved?(%{host: build}), do: MyApp.Builds.approved?(build)

  @impl true
  def approver(%{host: build}), do: %{id: build.approved_by_user_id}

  @impl true
  def on_gate(%{host: build}, step), do: MyApp.Builds.awaiting(build, step["name"])

  @impl true
  def on_done(%{host: build}), do: MyApp.Builds.complete(build)

  # {:retry, _} reopens the chain run so the next drive resumes at the failed
  # step; {:stop, _} leaves it failed. Either way drive/2 returns {:error, _}.
  @impl true
  def on_failed(%{context: %Oban.Job{attempt: n, max_attempts: n}}, _step, reason),
    do: {:stop, reason}

  def on_failed(_run, _step, reason), do: {:retry, reason}
end
```

It knows nothing about your queue — `drive/2` is an ordinary function call, and
its second argument is handed to every callback untouched, which is how the job
below reaches `on_failed/3`:

```elixir
def perform(%Oban.Job{args: %{"run_id" => id}} = job) do
  case MyApp.Builds.get!(id) |> MyApp.BuildDriver.drive(job) do
    {:ok, :done} -> :ok
    {:ok, :gated} -> :ok      # parked for a person; not a failure
    {:error, message} -> {:error, message}
  end
end
```

Every callback except `chain_run/1` is optional, and the defaults are the
cautious reading: a gate nobody taught it about holds rather than opening, and
a failure stops rather than retrying forever.

`Atelier.Chains.Driver` and `Atelier.Chains.Host` divide at the step boundary.
The host is what happens *inside* a step — the context its prompt reads, the
options its agent is built with, whether its output verifies. The driver is
what happens *between* them.

### One call, for the builder and for tests

Nothing to implement, and no resuming: it runs to the end or to the gate and
hands back the run.

```elixir
# `approve: true` approves inline, because the person who clicked Run is the
# person approving
{:ok, chain_run} =
  Atelier.run_chain(Atelier.chain("infra_build"), fixture, mode: :stubbed, approve: true)
```

`fixture` there is a saved input, which is what the builder runs a chain
against. In production the second argument is usually the input itself.

`mode` is `:replay`, `:stubbed` or `:integration`, exactly as for an agent. A
host's own production run passes `trusted: true`, which is what tells the
library this is not a person at a screen and the tools are the ones production
executes.

### Driving it yourself

The driver is built on these, and they are here if you want the loop rather
than the callbacks — a chain advanced from a LiveView, say, or from something
that is neither a job nor a test.

```elixir
# the chain itself: a row, looked up by the key its migration gave it. `nil`
# means it is not in this database, which on a deployed system means the
# migrations have not run.
chain = Atelier.chain("infra_build")

# open a run without running anything. Passing the chain runs its live version;
# pass `Atelier.chain_version("infra_build")` to pin the run to one instead.
{:ok, chain_run} =
  Atelier.start_chain(chain, %{"messages" => [%{"role" => "user", "content" => "a Phoenix app"}]},
    mode: :integration,
    trusted: true
  )

# one step at a time
case Atelier.advance_chain(chain_run) do
  {:advanced, chain_run} -> # a step finished; go round again
  {:gated, chain_run, step} -> # park it and ask somebody about step["name"]
  {:done, chain_run} -> # nothing left
  {:failed, chain_run, step, reason} -> # step["name"] failed with reason
end

# past a gate, once a person has said so
{:ok, chain_run} = Atelier.approve_chain(chain_run, actor)

# a failed run, reopened: recorded steps stay, the failed one is tried again
{:ok, chain_run} = Atelier.retry_chain(chain_run)
```

Whichever way you drive it, the record of which steps are done lives on the
chain run rather than in whoever is driving — so a run interrupted at step three
resumes at step three whether the builder, a job worker, or your own loop picks
it up.

## What the host supplies

A chain runs without a host: the runner sequences steps on its own, and a host
only adds what production needs around them, through `Atelier.Chains.Host`.
Every callback is optional, and configuring no host at all is a supported way
to run one.

```elixir
config :atelier, chain_host: MyApp.ChainHost

defmodule MyApp.ChainHost do
  @behaviour Atelier.Chains.Host

  # Values for the step's declared context variables, on top of the fixture's.
  # A step whose prompt reads {{workdir}} gets it here in production, and from
  # the fixture in a test.
  @impl true
  def step_context(chain_run, step) do
    run = my_run_for(chain_run)
    %{"workdir" => MyApp.workdir(run), "plan_json" => MyApp.plan_json(run) || ""}
  end

  # Options for Atelier.Runtime.build/2: a model the host already built, tools
  # bound through its own registry, tool_context, extra_middleware, callbacks.
  # In stubbed and replay modes the runner drops a :tools override, so a test
  # never binds a real implementation.
  @impl true
  def build_opts(chain_run, step) do
    [chat_model: MyApp.LLM.build(:infra_build), tools: MyApp.tools_for(step)]
  end

  # The completeness check a step names in `verify`. {:error, text} fails the
  # step, or repairs it when the step declares `repair`; the text is appended
  # to the repair prompt, so it should say what to fix.
  @impl true
  def verify(chain_run, _step, "terraform") do
    case MyApp.validate_terraform(my_run_for(chain_run)) do
      :ok -> :ok
      {:error, errors} -> {:error, errors}
    end
  end

  # :started, :completed, :failed, :repairing. Streaming, chat cards, audit
  # rows — anything that watches a run hangs off this.
  @impl true
  def on_step(event, chain_run, step, payload), do: MyApp.record_step(event, chain_run, step, payload)
end
```

The line to hold: a directive the model reads is part of the chain and belongs
in the definition or in `step_context/2`; a chat card is the host's and belongs
in `on_step/4`. Anything a builder test would need to be faithful goes in the
library's half.

## Editing a chain

A chain's arrangement is production behaviour, so it takes the path an agent's
prompt takes. Nothing publishes directly.

```elixir
# a chain authored in the builder: no live version, and a version 1 draft
{:ok, chain, draft} =
  Atelier.create_chain(
    %{key: "release_notes", name: "Release notes", steps: [%{"agent_key" => "conversation"}]},
    actor
  )

# or a draft from what is live
{:ok, draft} = Atelier.open_chain_draft(chain, actor)

# edit the step list — Atelier.Chains.Steps does the fiddly parts
alias Atelier.Chains.Steps

steps =
  draft.steps
  |> Steps.add("infra_build:cost-estimator", "Cost Estimator")
  |> Steps.move(2, :up)
  |> Steps.put_settings(1, %{"gate" => "approval", "verify" => "plan", "repair_max" => "3"})
  |> Steps.remove(4)

{:ok, draft} = Atelier.save_chain_draft(draft, steps, actor)

# then the gate everything goes through
{:ok, request} = Atelier.propose(chain, actor, %{title: "Approve before planning"})
{:ok, request} = Atelier.approve(request, someone_else)
{:ok, request} = Atelier.publish(request, actor)
```

`Steps` renumbers on every change, so positions never have to be edited by hand
and can never disagree with the order. `put_settings/3` takes what a form sends
— strings, blanks meaning unset — and is the same function the builder's step
dialog calls.

Reviewing a chain change reads as words rather than as two lists of maps:

```elixir
Atelier.review_diff(request)
#=> %{
#     "identical" => false,
#     "changed" => [
#       "step added: Cost Estimator",
#       "steps reordered: Generate Infrastructure List → Terraform Generator → …",
#       "Run Plan: pin v2 → v3",
#       "Run Plan: gate — → approval"
#     ],
#     "from" => [...], "to" => [...]
#   }
```

Publishing freezes the version, makes it live, clears the draft, and invalidates
the resolver cache for every agent the steps pin. The usual blockers apply, plus
two of the chain's own: a step whose agent version cannot be resolved, and a
`verify` the host does not offer.

While a change request proposes a draft, the draft cannot be discarded — the
request's candidate *is* that version row, and deleting it would leave a request
that can never publish and cannot say why. Withdraw it first.

## Testing a chain

A chain is a subject, like an agent and a tool, so it has the same three
screens and the same vocabulary: fixtures, test cases, runs.

```elixir
subject = Atelier.Subject.chain(chain)

# a fixture is the first step's input and the context every step reads
{:ok, fixture} =
  Atelier.create_fixture(subject, %{
    name: "a small Node app",
    input: %{
      "messages" => [%{"role" => "user", "content" => "Build me infrastructure"}],
      "context" => %{"workdir" => "/tmp/chain-test", "plan_json" => "{}"}
    }
  })

# a case says what has to be true of the last step's answer
{:ok, test_case} =
  Atelier.create_test_case(subject, %{
    name: "plans a database",
    fixture_id: fixture.id,
    assertions: [
      # A tier of its own for chains: did this step actually complete?
      %{"tier" => "structural", "kind" => "step_completed", "config" => %{"name" => "Run Plan"}},
      %{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "aws_db_instance"}}
    ]
  })

# the suite, against a chain version, through the runner production drives
{:ok, test_run} = Atelier.run_suite(subject, Atelier.chain_version(chain.key))
```

A chain case runs the whole chain and approves its gate as it goes: the suite is
the person who would have approved, and a suite that parked at a gate would
never report. Tools are stubbed unless the run asks for `:integration`, so a
chain test exercises the production code path without touching anything real.

## Reading a run afterwards

Each step's turns are captured as a trace, and each trace records the chain run
and step that produced it, so a run reads step by step:

```elixir
chain = Atelier.chain("infra_build")
{:ok, chain_run} = Atelier.run_chain(chain, fixture, mode: :stubbed, approve: true)

Atelier.chain_step_runs(chain_run)      # one run per step attempt, in order
Atelier.chain_run_traces(chain_run.id)  # the traces those steps produced
Atelier.chain_runs(chain_id: chain.id, status: "error", order: {:duration, :desc})
```

What the chain run itself records:

- `execution["steps"]` — one entry per completed step: position, name, the run
  that produced it, and its output.
- `execution["attempts"]` — every attempt per position, so a step that repaired
  twice shows three runs.
- `execution["interactions"]` — every step's turns, concatenated, so an
  assertion written against an agent run reads a chain run unchanged.
- `response` — the last step's answer.

In the UI this is the chain's Traces screen: every run of the chain, and inside
one, each step with what it was handed, what it answered, how the next step
reads it, and a link to the full trace of every attempt.

## Where the pieces live

| Module | What it does |
|---|---|
| `Atelier.Chains` | chains and versions: author, draft, publish, resolve a step |
| `Atelier.Chains.Steps` | editing a step list, as pure functions |
| `Atelier.Chains.Diff` | what changed between two arrangements, in words |
| `Atelier.Chains.Runner` | running one step: hand-off, gate, verify, repair |
| `Atelier.Chains.Driver` | the loop between steps, with the decisions left to you |
| `Atelier.Chains.Host` | what a host adds inside a step |
| `Atelier.Migration.ChainBuilder` | writing a chain out in a migration |

Everything above is reachable from `Atelier`, which is the public API. The
modules themselves are internal apart from the last three: `Chains.Driver` and
`Chains.Host` are behaviours you implement, and `Migration.ChainBuilder` is
called from a migration.

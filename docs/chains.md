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

  @chains [
    %{
      key: "infra_build",
      name: "Infrastructure build",
      description: "Requirements in, planned infrastructure out.",
      steps: [
        %{name: "Generate Infrastructure List",
          agent_key: "infra_build:generate-infrastructure-list"},
        %{name: "Terraform Generator", agent_key: "infra_build:terraform-generator",
          verify: "terraform", repair: %{max: 3}, context: ["workdir"]},
        %{name: "Cost Estimator", agent_key: "infra_build:cost-estimator",
          context: ["workdir"]},
        %{name: "Run Plan", agent_key: "infra_build:run-plan",
          gate: "approval", verify: "plan",
          repair: %{max: 3, step: "Terraform Generator"}, context: ["workdir"]},
        %{name: "Ensure Data Safety", agent_key: "infra_build:ensure-data-safety",
          context: ["plan_json"]}
      ]
    }
  ]

  def up, do: Atelier.Migration.import_chains(@chains)
  def down, do: Atelier.Migration.remove_chains(["infra_build"])
end
```

`position` comes from the order you wrote the steps in, and `agent_version`
defaults to `1` — the version an import writes. A step that should follow its
agent's live version says `follow_live: true` instead. A step naming an agent
the database does not have raises, rather than importing cleanly and failing on
its first run.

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

The runner persists everything, so a chain run is resumable from either side.

```elixir
# open a run without running anything
{:ok, chain_run} = Atelier.start_chain(chain, fixture, mode: :integration, trusted: true)

# one step at a time — this is the loop a host's job worker writes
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

For the builder, and for tests, one call loops for you:

```elixir
# runs to the end or to the gate; `approve: true` approves inline, because the
# person who clicked Run is the person approving
{:ok, chain_run} = Atelier.run_chain(chain, fixture, mode: :stubbed, approve: true)
```

`mode` is `:replay`, `:stubbed` or `:integration`, exactly as for an agent. A
host's own production run passes `trusted: true`, which is what tells the
library this is not a person at a screen and the tools are the ones production
executes.

Here is the whole of a host's worker loop, from this repository:

```elixir
defp advance(run, chain_run, job) do
  case Atelier.advance_chain(chain_run) do
    {:advanced, chain_run} ->
      advance(InfraBuild.get_run!(run.id), chain_run, job)

    {:gated, chain_run, step} ->
      run = InfraBuild.get_run!(run.id)

      if InfraBuild.approved?(run) do
        {:ok, chain_run} = Atelier.approve_chain(chain_run, %{id: run.approved_by_user_id})
        advance(run, chain_run, job)
      else
        {:ok, _} = InfraBuild.mark_awaiting_approval(run, step["name"])
        :ok
      end

    {:done, _chain_run} ->
      {:ok, _} = InfraBuild.complete(InfraBuild.get_run!(run.id))
      :ok

    {:failed, chain_run, step, reason} ->
      handle_failure(InfraBuild.get_run!(run.id), chain_run, step["name"], reason, job)
  end
end
```

The record of which steps are done lives on the chain run, not in whoever is
driving, so a run interrupted at step three resumes at step three whether the
builder or a job worker picks it up.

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
| `Atelier.Chains.Runner` | running one: hand-off, gate, verify, repair |
| `Atelier.Chains.Host` | what a host adds around a run (optional) |

Everything above is reachable from `Atelier`, which is the public API; the
modules themselves are internal apart from `Atelier.Chains.Host`, which you
implement.

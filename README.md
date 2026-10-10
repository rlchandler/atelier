# Atelier

Versioned agent definitions for [Sagents](https://hex.pm/packages/sagents): edit
a prompt, test it, review the change, publish it without a deploy, and roll it
back.

`sagents_live_debugger` shows you what an agent is doing right now and keeps
nothing. This is the other half — what an agent *is*, as data you can version,
test, review, and ship.

> **Status: not published.** The definition format becomes a public API the
> moment it is, so it should survive real use before anyone else builds on it.

## What you get

An agent's prompt, tools, model, output schema, and middleware become rows
rather than code. From there:

- a **draft** you can edit and run against saved inputs, without touching what
  is live
- a **regression library** whose cases outlive the version they were written
  against
- a **change request** somebody other than the author approves — the only route
  to production
- **rollback** that needs no approval, because requiring quorum to undo a bad
  publish makes the outage longer
- **transfer between environments**, where the strongest thing a transfer can do
  is create a draft

## Install

Six packages, and you take the ones you use:

```elixir
def deps do
  [
    # The control plane: definitions, versions, review, publish, the engine.
    # No Phoenix and no agent framework — it brings `atelier_spec` with it.
    {:atelier, "~> 0.1"},

    # The builder's screens, mounted into your own router.
    {:atelier_web, "~> 0.1"},

    # A runtime adapter. One per agent framework — take the one you run.
    {:atelier_sagents, "~> 0.1"},
    {:atelier_langchain, "~> 0.1"}
  ]
end
```

A host that only stores and reviews definitions takes the first. One that runs
them takes an adapter: `atelier_sagents` for a [Sagents](https://hex.pm/packages/sagents)
agent, `atelier_langchain` to run a [LangChain](https://hex.pm/packages/langchain)
chain directly. One that wants people editing prompts in a browser takes the
builder. `atelier_spec` is what an adapter depends on and what a definition *is*:
values, patterns, the wire format, and the ports — no database.
`atelier_runner` is the part that runs agents — it arrives with `atelier`, and
on its own it runs agents in a sandbox that cannot reach your database, through
a runner API your app serves (see "Running agents somewhere else" below).

Six packages and six repositories, one each:
[atelier](https://github.com/rlchandler/atelier),
[atelier_spec](https://github.com/rlchandler/atelier_spec),
[atelier_runner](https://github.com/rlchandler/atelier_runner),
[atelier_web](https://github.com/rlchandler/atelier_web),
[atelier_sagents](https://github.com/rlchandler/atelier_sagents),
[atelier_langchain](https://github.com/rlchandler/atelier_langchain). Until the
first release they are not on Hex, so take them from git — the version
requirements above are what the deps become once they are published:

```elixir
{:atelier, github: "rlchandler/atelier"}
```

Which adapter you run is `config :atelier, runtime:`, and the library never names
one. Writing a third is `Atelier.Runtime` plus
`Atelier.Test.RuntimeConformance`, the suite both shipped adapters pass.

Five steps, and then you are done. Each is one line except the config block.

**1. Configure it.** Your repo, your pubsub, the providers you reach, and the
tools you wrote.

```elixir
# config/config.exs
config :atelier,
  repo: MyApp.Repo,
  pubsub: MyApp.PubSub,
  providers: [
    anthropic: [
      module: LangChain.ChatModels.ChatAnthropic,
      api_key: {:system, "ANTHROPIC_API_KEY"}
    ]
  ],
  runtime: Atelier.Runtime.Sagents,
  tools: [MyApp.Tools.Weather]
```

A tool is a module implementing `Atelier.Tool` — a name, the arguments it
reads, what it returns, and `run/2`. Listing it is what registers it: the
publish gate, the catalog, and the runtime all read that list. Middleware
works the same way when you have your own (`middleware: [Audit: MyApp.Audit]`);
the framework's own middleware is registered already.

**2. Add it to your supervision tree**, after the repo and the pubsub — it
starts the subscriber that drops a cached definition when another node
publishes one.

```elixir
# lib/my_app/application.ex
children = [MyApp.Repo, {Phoenix.PubSub, name: MyApp.PubSub}, Atelier]
```

**3. Migrate.** Versioned rather than one big schema, so upgrading the package
gives you a migration to run rather than a diff to reconstruct. Your Repo can be
**Postgres or SQLite**. On SQLite it needs `default_transaction_mode: :immediate`
and a few recommended settings, all in `docs/sqlite.md`; Atelier checks them at
boot.

```elixir
# priv/repo/migrations/..._add_atelier.exs
defmodule MyApp.Repo.Migrations.AddAtelier do
  use Ecto.Migration

  def up, do: Atelier.migrate(to: 26)
  def down, do: Atelier.migrate(down_to: 0)
end
```

**4. Mount the screens.** They expand inside your router rather than behind a
`forward`, so your pipelines apply and LiveView connects the way it does
everywhere else. Authentication is yours: the library has no idea who a user is
and should not pretend to.

```elixir
# lib/my_app_web/router.ex
defmodule MyAppWeb.Router do
  use MyAppWeb, :router
  use Atelier.Router

  scope "/" do
    pipe_through [:browser, :require_admin]
    atelier "/agents", on_mount: [MyAppWeb.RequireAdmin]
  end
end
```

**5. Write your tools.** One module per tool, implementing `Atelier.Tool`,
listed in config. That is the only behaviour an ordinary host writes.

Everything else has a shipped default or is optional. These are the names you
meet when the default does not fit, because `@behaviour` names a module and
hiding it would hide the compiler's "function required by behaviour X is not
implemented" message — one of the most useful things you get.

| Behaviour | When you would implement it |
|---|---|
| `Atelier.Tool` | **always** — one per tool |
| `Atelier.Runtime` | never, usually: `Atelier.Runtime.Sagents` ships. Whether a node may spend is `config :atelier, spend:`, not a runtime of your own |
| `Atelier.Tools.Registry` | tools discovered some way other than a list of modules |
| `Atelier.Middleware.Registry` | middleware discovered some way other than `config :atelier, middleware:` |
| `Atelier.Context.Registry` | *optional* — which context variables each agent's call site supplies, so publishing refuses a prompt that asks for one it cannot get |
| `Atelier.Engine.Host` | *optional* — what you add *inside* a composition's node: context, agent options, checks, node events |
| `Atelier.Engine.Driver` | *optional* — the loop *between* nodes: `use` it and implement the decisions, not the loop |
| `Atelier.Files` | *optional* — which tools write files and where they may be read back, so a trace or run can show the file in a modal |

The smallest working host is
[`hello_agent`](https://github.com/rlchandler/atelier_examples/tree/main/hello_agent)
in `atelier_examples`: one agent, one tool,
and the builder's screens on a port.

The builder's pages load **your** LiveView client bundle — the client has to
match your `phoenix_live_view` version, so vendoring a copy here would skew the
first time you upgraded. It defaults to `/assets/js/app.js`, and configuring your
endpoint lets it resolve the digested path in production:

```elixir
config :atelier,
  endpoint: MyAppWeb.Endpoint,
  live_socket_js: "/assets/js/app.js"
```

Without `endpoint` the raw path is used, which works but means browsers may cache
a stale bundle across a deploy.

## Using it

**`Atelier` is the API.** Everything an application does goes through that
one module, named for what you are trying to do rather than how the library
stores it:

```elixir
# bring agents in from a migration, so they can be edited without a deploy —
# the one supported way into a fresh database. Compositions travel in the same
# bundle, and arrive with it.
Atelier.import_bundle(File.read!("priv/repo/seeds/agents.json"))

# build the agent your runtime would run, and get it back instead of running
# it: the live definition, resolved through the cache, its prompt's variables
# filled from `context:`, its tools bound to the modules you listed
{:ok, agent} = Atelier.build_agent("conversation",
  agent_id: conversation_id, context: %{"customer" => name})

# the definition itself, when you want to look at it — cache, then database,
# then this node's last-known copy. Raises if none of them can answer.
Atelier.definition("conversation")

# the review path: nothing reaches production any other way
{:ok, draft} = Atelier.open_draft(agent, actor)
{:ok, _} = Atelier.save_draft(draft, Atelier.put_prompt(definition, new), actor)
{:ok, cr} = Atelier.propose(agent, actor, %{title: "Be terse"})
[] = Atelier.blockers(cr, reviewer)
{:ok, cr} = Atelier.approve(cr, reviewer)
{:ok, _} = Atelier.publish(cr, reviewer)
```

`h Atelier` is the tour; the moduledoc groups every function by what it is
for. The other names you will ever write are the behaviours above, the three
structs you pattern-match — `Atelier.Definition`, `Atelier.Actor`, and
`Atelier.Subject` — `Atelier.Router`, and `Atelier.Runtime.Sagents` in config.

Everything else in the package is internal. It is fully documented — run
`mix docs.internal` if you are debugging the library — but naming it from your
application couples you to something that will move, and a boundary test in this
repo says so.

## Testing

`Atelier.Test` carries what a test suite needs and application code should
never have: a stub runtime that records instead of spending, draft and change
request builders, `force_publish/2`, assertions.

```elixir
defmodule MyApp.AgentTest do
  use MyApp.DataCase
  import Atelier.Test

  setup do
    install_stub_runtime()
    :ok
  end

  test "a terser prompt still names the tool" do
    {_agent, cr} = propose("conversation", author(), &Atelier.put_prompt(&1, "Be terse."))
    {:ok, _} = approve_and_publish(cr, reviewer())

    assert Atelier.definition("conversation").system_prompt == "Be terse."
  end
end
```

It ships in the package and is loaded in every environment, the same way
`Phoenix.ConnTest` and `Ecto.Adapters.SQL.Sandbox` are. Test-env-only is not
something Mix can express within a single package — a dependency compiles under
its own `MIX_ENV`, which is `:prod` whatever the parent is doing — so what keeps
`force_publish/2` out of application code is a boundary test rather than the
module's absence. That is the stronger of the two anyway: it fails the build
with a file and a line.

`use Atelier.Test.Suite` generates one ExUnit test per case in a bundle, read
from the committed file rather than the database, so your agent suite runs in a
fresh checkout with no database and no API keys — in the same CI step, with the
same output, as everything else. A bundle is frozen, so it checks the cases that
were frozen, not every case the database now holds.

### Fixtures, test cases, runs

One vocabulary, for an agent, a tool, or a composition — the `Atelier.Subject`:

- a **fixture** is a saved input: messages and context for an agent or a
  composition, arguments for a tool
- a **test case** is a fixture plus what has to be true of the answer, as
  assertions, and records how much of the agent it runs (`replay`, `stubbed`,
  `integration`)
- a **run** is what happened when a fixture or a case was run against a
  target — a draft, a version, the unsaved working copy, a tool's contract, a
  composition version

```elixir
subject = Atelier.Subject.agent(agent)
{:ok, fixture} = Atelier.create_fixture(subject, %{name: "asks about deploys", input: %{"messages" => [...]}})

{:ok, _case} =
  Atelier.create_test_case(subject, %{
    name: "mentions rollbacks",
    fixture_id: fixture.id,
    test_class: "stubbed",
    assertions: [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "rollback"}}]
  })

# the suite, or a selection — a selection is a partial run and never publish evidence
{:ok, test_run} = Atelier.run_suite(subject, definition)
{:ok, partial} = Atelier.run_suite(subject, definition, case_ids: [id])

# a composition, through the engine production drives; a host adds context and
# checks via Atelier.Engine.Host, and drives it with Atelier.Engine.Driver
{:ok, run} = Atelier.run_composition(version, input, mode: :stubbed)
```

The same three screens serve every subject in the UI, and a run dialog opens
from the draft editor, an agent's page, a version, a tool, or a composition
without leaving it.

Compositions have more to them than one line can carry — patterns, shared
state, gates, verification and repair, and the review path an arrangement takes
to production. [docs/compositions.md](docs/compositions.md) is the whole of
it.

## Traces

Capture is the library's too. Declare the fields a trace should carry from
your application — a conversation, a run, a job — name the shipped middleware
in your registry, and a trace appears under its agent as soon as the switch is
on:

```elixir
config :atelier,
  correlation: [
    conversation_id: [type: :binary_id, label: "Conversation", filter: true, index: true],
    oban_job_id: [type: :integer, column_type: :bigint, label: "Job", filter: true]
  ],
  correlation_links: MyApp.CorrelationLinks,   # Atelier.Correlation.Links: where a value leads
  files: MyApp.AgentFiles,                     # Atelier.Files: the files tool calls wrote, read back
  capture: false, sample_rate: 1.0, redact: true, retention_days: 7

# what only the process knows — set by your job runner, read by every trace inside it
Atelier.Correlation.Ambient.put(oban_job_id: job.id)

Atelier.set_observability(:capture, true)      # cluster-wide, until the next restart
Atelier.traces(agent_key: "conversation", filter: [conversation_id: id])
```

The columns for your declared fields are generated by the library's migration;
`Atelier.correlation_diff/0` names any you declared afterwards. A trace records
the agent key and version it was built from, so *what did v7 do in production*
is a filter rather than a reconstruction.

Every captured turn can become a **fixture** on its agent, with what
production answered recorded as a `baseline` run against it; the draft
editor opens on that fixture, and each run of the edited prompt reads
against the baseline on the runs screen. That is the whole loop from "this
went wrong in production" to "here is the prompt that fixes it", and it goes
through a change request like any other edit.

```elixir
{:ok, fixture} = Atelier.fixture_from_trace(trace, event)
[baseline] = Atelier.runs(agent.id, fixture_id: fixture.id)   # target "captured"
```

## The assistant

Every screen has an **Ask** button. Behind it is an agent that reads what is
on the page and edits it on the person's behalf: a terser prompt on the
working copy, a fixture written from a sentence, assertions from "it must
mention the rollback command", a prompt fix proposed from a bad run. Its
edits land where the person's would — in the form, unsaved — and it acts as
the signed-in person with their permissions. It cannot approve, publish, or
delete, and it is itself an Atelier agent (`atelier:assistant`): the library's
own migration writes it into your database, and from then on its prompt is
yours to edit, test, and publish like any other.

```elixir
config :atelier, assistant: [provider: "anthropic", model: "claude-sonnet-5"]
```

The model is read at migration time, so an environment pointed at another
provider gets that provider.

A screen of your own gets the assistant by implementing
`Atelier.Assistant.Surface` — what it can read there, what it may do — and
attaching it in the LiveView; the panel, the streaming, and the spend gate
are the library's. Each turn runs through your `Atelier.Runtime`, so the
switch that gates every builder run gates this one, and with capture on the
turn is a trace under `atelier:assistant`.

## What this package will not do

**Run tools you author in a web form.** Contracts — name, description, input
schema — are data and editable here. Behaviour stays Elixir in your application,
reviewed as code. Arbitrary tool behaviour authored through a browser is remote
code execution with a nicer UI, and there is no mechanism for it.

**Let a definition choose where the money goes.** A definition names a provider
as a *string* — it is a row somebody edited in a browser, restored from a
backup, or pushed from another environment. `providers:` is what turns that
string into something that can spend, and it lives in config, which no
definition can reach. A name that is not in the table resolves to nothing
rather than to an atom minted from a stored value, and the credential is read
at the moment it is used rather than held.

**Publish anything without a person.** There is no direct publish path, and one
added "to be gated later" never gets gated. Break-glass exists for incidents and
is permanently recorded.

**Consume MCP servers.** It *serves* your tool catalog as MCP. It will not import
someone else's tools: that is remote execution you do not control, behind a
publish gate that then depends on a third party being up.

## Configuration

| Key | Default | What it does |
|---|---|---|
| `repo` | — | your `Ecto.Repo` (required): Postgres, or SQLite through `ecto_sqlite3` (`docs/sqlite.md`) |
| `providers` | `[]` | how to reach each provider: module, credential, endpoint |
| `runtime` | — | your `Atelier.Runtime` (required to run anything; `Atelier.Runtime.Sagents` ships) |
| `tools` | `[]` | the modules implementing `Atelier.Tool` |
| `middleware` | `[]` | your own middleware, by name: `[Audit: MyApp.Audit]` or `[Audit: [module: ..., description: ..., options: [...]]]` |
| `tool_registry` | shipped | your `Atelier.Tools.Registry`, if a list of modules does not describe your tools |
| `middleware_registry` | shipped | your `Atelier.Middleware.Registry`, likewise |
| `context_registry` | `nil` | your `Atelier.Context.Registry` |
| `spend` | `true` | whether this node may call a provider for a builder run or an assistant turn: a boolean, a zero-arity function, or an MFA. A host's own `trusted: true` runs are not asked |
| `pubsub` | — | your `Phoenix.PubSub` (required) |
| `correlation` | `[]` | declared trace correlation fields |
| `correlation_links` | `nil` | your `Atelier.Correlation.Links`: where a correlation value leads |
| `files` | `nil` | your `Atelier.Files`: which tool calls wrote files, and reading them back for the "View file" modal |
| `capture` | `false` | whether traces are recorded at all |
| `sample_rate` | `1.0` | the fraction of traces kept, decided once per trace |
| `redact` | `true` | mark secret-looking values in captured payloads |
| `retention_days` | `7` | how long `Atelier.prune_traces/1` keeps a trace |
| `only_kinds`, `only_correlation` | `nil` | capture allowlists, for debugging one thing in production |
| `collector_high_water` | `5000` | buffered events before the collector sheds, counting what it dropped |
| `assistant` | `[]` | the assistant's model, `[provider:, model:]`; unset means the Ask panel cannot run |
| `quarantine_flips` | `3` | flip-flops before a flaky case is demoted |
| `quarantine_max_age_days` | `30` | how long a case may sit quarantined |
| `cassette_cadence` | `:weekly` | how often recordings refresh |
| `budget_cap` | `nil` | cost ceiling per suite run; unset measures instead of guessing |
| `transfer_key` | `nil` | this environment's inbound transfer key; unset means the API does not exist |
| `secret_key` | `nil` | encrypts peer API keys at rest |
| `store` | `Atelier.Store.Ecto` | where the run path reads and writes: your database, or `{Atelier.Store.HTTP, base_url: ..., key: ...}` from a sandbox |
| `runner_keys` | `[]` | named keys the runner API accepts; unset means the API does not exist |
| `runner_key_verifier` | `nil` | your `Atelier.RunnerKeys.Verifier`, for runner tokens you issue yourself, such as one per sandboxed run |
| `blobs` | `Atelier.Blobs.Database` | where the bytes of files a runner uploads are kept |
| `max_file_bytes` | `10_000_000` | the largest file a runner may upload |
| `definition_ttl` | `30_000` | with a remote store, how long a resolved definition is served before it is read again (ms) |
| `sync_interval` | `definition_ttl` | with a remote store, how often the observability switches are copied (ms) |
| `stream_socket` | `nil` | in a sandbox: the host's runner socket, to stream over a channel (needs `slipstream`) |
| `stream_fallback` | `true` | send a stream batch over the runner API when the channel cannot take it |
| `stream_buffer` | `2000` | stream events a runner holds while it cannot send, before shedding deltas |
| `stream_result_bytes` | `16384` | how much of a tool's result a `tool_result` stream event carries |
| `stream_rate_limit` | `2000` | stream events a second the host accepts from one runner connection |

Every threshold is configuration rather than a constant, because another
consumer's traffic, costs, and tolerance for flakiness will not match ours —
and a number hardcoded here is a number that makes the library wrong for them.

## Running agents somewhere else

An agent that has to run in a sandbox — a Fly sprite, a VM with its own disk —
that cannot reach your database runs there with `atelier_runner` alone, and
reads and writes through a runner API your app serves:

```elixir
# your app's router
scope "/" do
  atelier_runner_api "/atelier/api/runner"
end

# your app's config
config :atelier, runner_keys: [build_pool: System.get_env("ATELIER_RUNNER_KEY")]
```

A run can also **stream** what its agent is doing — tokens, tool calls,
composition nodes — onto your PubSub as it happens, from your app or from a
sandbox: pass `stream: "conv-123"` and `Atelier.Stream.subscribe("conv-123")`.

The sandbox depends on `atelier_runner` and an adapter, configures
`config :atelier_runner, store: {Atelier.Store.HTTP, base_url: ..., key: ...}`,
and puts `Atelier.Runner` in its supervision tree. Runs, traces, suite results
and the files its tools write land in your database, where the builder shows
them. `docs/remote-runner.md` is the guide; `atelier_examples/hello_runner` is
the smallest one.

## Mix tasks

Each links to its own page: `Mix.Tasks.Atelier.Snapshot`,
`Mix.Tasks.Atelier.Import`, `Mix.Tasks.Atelier.Test`,
`Mix.Tasks.Atelier.Pull`, `Mix.Tasks.Atelier.Push`.

```
mix atelier.snapshot --out FILE     freeze this database as one bundle
mix atelier.snapshot --agent KEY    one agent, with the contracts it names
mix atelier.snapshot --composition K one composition, with the agents its nodes pin
mix atelier.import FILE             read a bundle in; --on-conflict skip|draft
                                    skip leaves a duplicate alone; draft opens
                                    one for it, or updates the one already open
mix atelier.test [--live]           every agent, tool, and composition suite
mix atelier.test --agent KEY        one subject; also --tool NAME, --composition KEY
mix atelier.pull --from NAME        bring definitions from another environment
mix atelier.push --to NAME          send one there, where it lands as a draft
```

A bundle is the backup, the restore, the migration's initial import, and what
a transfer moves — one artifact in one format. Neither `import` nor `pull`
publishes: a change reaches production through a change request, however it
arrived.

## The rule this package is built under

Nothing in `lib/` references a host application. It takes its repo, its model
construction, and its correlation fields through configuration and behaviours,
and it is compiled as a separate application so the compiler — not a convention —
enforces it.

## License

Apache-2.0, matching `sagents` and `sagents_live_debugger`.

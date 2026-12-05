# Atelier

**Versioned agent definitions for Elixir.** Atelier stores an AI agent's prompt,
tools, model, output schema and middleware as data in your database instead of
in your code. You can then edit a prompt in the browser, test it against saved
inputs, have someone else review the change, publish it without a deploy, and
roll it back in one step.

It runs agents built on [Sagents](https://hex.pm/packages/sagents) or
[LangChain](https://hex.pm/packages/langchain). Tools you write stay ordinary
Elixir modules in your application.

> **Status: pre-release.** Atelier is not on Hex yet, and the definition format
> may still change before the first release. Install it from git (see
> [Installation](#installation)).

## What it does

Most agent code hardcodes the prompt. Changing a single sentence then means a
pull request, a deploy and no easy way to tell whether the new prompt is better.
Atelier turns the agent into a record with a lifecycle:

1. **Draft.** Edit a copy of the live definition. Run it against saved inputs
   without touching what is in production.
2. **Test.** Keep a regression library of *fixtures* (saved inputs) and *test
   cases* (fixtures plus assertions about the answer). The cases outlive the
   version they were written against.
3. **Review.** Open a *change request*. Someone other than the author approves
   it. This is the only way a change reaches production.
4. **Publish.** The new version goes live on every node without a deploy.
5. **Roll back.** Restoring the previous version needs no approval, because
   requiring a quorum to undo a bad publish only makes the outage longer.

Around that lifecycle:

- **A builder UI.** LiveView screens for the agent list, the draft editor, diffs,
  change requests, the test suite, runs and traces, mounted inside your own
  router.
- **Compositions.** Several agents versioned and reviewed as one unit: chains,
  graphs, routers and parallel judges, with shared state, approval gates and
  repair. See [docs/compositions.md](docs/compositions.md).
- **Traces.** Capture what an agent did in production, filter it by your own
  fields (a conversation, a job), and turn any captured turn into a fixture.
- **Moving between environments.** A *bundle* is one JSON file that serves as
  the backup, the restore, the seed and what a transfer moves. An imported
  change always arrives as a draft, never as a publish.
- **Remote runners.** Run agents in a sandbox with no database access (a Fly
  sprite, a VM, a CI box), with everything they record landing in your database.
- **An assistant.** An **Ask** button on every screen. It reads the page and
  edits on the person's behalf, and it is itself an Atelier agent you can
  edit and publish.

### What it looks like

These screenshots come from the
[`hello_agent`](https://github.com/rlchandler/atelier_examples/tree/main/hello_agent)
and [`story_driver`](https://github.com/rlchandler/atelier_examples/tree/main/story_driver)
example apps.

**An agent and its live version.** The prompt, model, tools and context
variables all come from the database.

![The hello agent's page in the builder, showing its live version, model, tools and system prompt](docs/images/agent.png)

**Editing a draft.** Changes stay in the draft until a change request publishes
them. The sidebar shows what has changed from the live version.

![The draft editor with an edited system prompt](docs/images/draft.png)

**Reviewing a change request.** The reviewer sees the diff, what the change
reaches and the test evidence before approving.

![A change request showing a two-line prompt diff and its evidence](docs/images/change-request.png)

**A captured trace.** Every turn, tool call and token count from a production
run. Any turn can become a test fixture.

![A trace of the hello agent calling the clock tool, with Create fixture buttons on each turn](docs/images/trace.png)

**A composition.** Two agents versioned as one, each pinned to an agent version,
with an approval gate before the second.

![The story composition: an outline node and a write node with an approval gate](docs/images/composition.png)

### What it will not do

- **Run tools authored in a web form.** A tool's contract (name, description,
  input schema) is data you can edit. Its behaviour stays Elixir in your
  application, reviewed as code. Arbitrary tool code written in a browser would
  be remote code execution with a nicer UI.
- **Let a definition choose where the money goes.** A definition names its
  provider as a string. Only your config turns that string into credentials,
  and a name that is not in your config resolves to nothing.
- **Publish anything without a person.** There is no direct publish path.
  Break-glass exists for incidents and is permanently recorded.
- **Consume MCP servers.** Atelier *serves* your tool catalog as MCP, but it will
  not import someone else's tools behind your publish gate.

### The packages

Atelier is six packages, each in its own repository. Take the ones you use.

| Package | What it is | You need it when |
|---|---|---|
| [`atelier`](https://github.com/rlchandler/atelier) | The control plane: definitions, versions, review, publish, traces, bundles, migrations | always |
| [`atelier_web`](https://github.com/rlchandler/atelier_web) | The builder's LiveView screens, and the API remote runners call | people edit agents in a browser, or you run agents remotely |
| [`atelier_sagents`](https://github.com/rlchandler/atelier_sagents) | Runtime adapter for Sagents | your agents are Sagents agents |
| [`atelier_langchain`](https://github.com/rlchandler/atelier_langchain) | Runtime adapter for LangChain | you run LangChain chains directly |
| [`atelier_runner`](https://github.com/rlchandler/atelier_runner) | The run path, with no database | comes with `atelier`; on its own, in a sandbox |
| [`atelier_spec`](https://github.com/rlchandler/atelier_spec) | What a definition *is*: values, patterns, the wire format | comes with the others; for writing a new adapter |

Dependencies point one way: `atelier_spec` ← `atelier_runner` ← `atelier` ←
`atelier_web`, with the adapters built on `atelier_runner`.

## Installation

### Requirements

- Elixir 1.15 or later (CI runs Elixir 1.19 on OTP 28)
- An Ecto repo on **Postgres** or **SQLite** (SQLite needs a few settings; see
  [docs/sqlite.md](https://github.com/rlchandler/atelier/blob/main/docs/sqlite.md))
- `Phoenix.PubSub`
- For the builder screens: Phoenix 1.7+ and Phoenix LiveView 1.0+
- To run agents: Sagents or LangChain, and credentials for a model provider

### Add the dependencies

Until the first release, take the packages from git:

```elixir
# mix.exs
def deps do
  [
    {:atelier, github: "rlchandler/atelier"},
    # optional: the builder's screens
    {:atelier_web, github: "rlchandler/atelier_web"},
    # one runtime adapter: the one for the framework you run
    {:atelier_sagents, github: "rlchandler/atelier_sagents"}
    # or {:atelier_langchain, github: "rlchandler/atelier_langchain"}
  ]
end
```

Each package brings the ones it depends on. Once published, these become
`{:atelier, "~> 0.1"}` and so on.

### 1. Configure it

Tell Atelier about your repo, your PubSub, the providers you use, your runtime
adapter, and your tools:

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

Credentials are read when they are used, not when config loads. Every other
option has a default; see the [configuration reference](#configuration).

### 2. Add it to your supervision tree

After the repo and PubSub. It drops cached definitions when another node
publishes.

```elixir
# lib/my_app/application.ex
children = [MyApp.Repo, {Phoenix.PubSub, name: MyApp.PubSub}, Atelier, MyAppWeb.Endpoint]
```

### 3. Run the migrations

Atelier's schema is versioned, so upgrading the package gives you one more
migration to run, not a diff to reconstruct.

```elixir
# priv/repo/migrations/20260101000000_add_atelier.exs
defmodule MyApp.Repo.Migrations.AddAtelier do
  use Ecto.Migration

  def up, do: Atelier.migrate(to: 26)
  def down, do: Atelier.migrate(down_to: 0)
end
```

On SQLite your repo needs `default_transaction_mode: :immediate`. Atelier checks
the settings it needs at boot. See [docs/sqlite.md](https://github.com/rlchandler/atelier/blob/main/docs/sqlite.md).

### 4. Mount the builder (optional, needs `atelier_web`)

The screens expand inside your router rather than behind a `forward`, so your
pipelines and authentication apply. Atelier never authenticates anyone. Your
pipeline puts an `Atelier.Actor` in `conn.assigns.atelier_actor`, saying who the
person is and what they may do (view, draft, execute, approve, publish).

```elixir
# lib/my_app_web/router.ex
defmodule MyAppWeb.Router do
  use MyAppWeb, :router
  use Atelier.Router

  scope "/" do
    pipe_through [:browser, :require_admin, MyAppWeb.Plugs.AtelierActor]
    atelier "/agents"
  end
end
```

```elixir
# lib/my_app_web/plugs/atelier_actor.ex
defmodule MyAppWeb.Plugs.AtelierActor do
  @behaviour Plug

  def init(opts), do: opts

  def call(conn, _opts) do
    user = conn.assigns.current_user

    actor =
      Atelier.Actor.new(user.id,
        name: user.name,
        permissions: Atelier.Actor.permissions()
      )

    Plug.Conn.assign(conn, :atelier_actor, actor)
  end
end
```

The builder loads **your** LiveView client bundle, so the client always matches
your `phoenix_live_view` version. Point it at the bundle, and give it your
endpoint so it resolves the digested path in production:

```elixir
config :atelier,
  endpoint: MyAppWeb.Endpoint,
  live_socket_js: "/assets/js/app.js"
```

### 5. Write your tools

A tool is a module implementing `Atelier.Tool`, listed under `tools:` in config.
For most hosts it is the only behaviour they write. See
[Defining a tool](#defining-a-tool) below.

## Usage

### Start from an example

The [atelier_examples](https://github.com/rlchandler/atelier_examples)
repository has complete, tested host applications. Each is its own Mix project:

| Example | What it shows |
|---|---|
| [`hello_agent`](https://github.com/rlchandler/atelier_examples/tree/main/hello_agent) | **Start here.** The smallest host: one agent, one tool, and the builder at `/atelier` |
| [`story_by_hand`](https://github.com/rlchandler/atelier_examples/tree/main/story_by_hand) | A two-agent composition with an approval gate, driven by your own loop |
| [`story_driver`](https://github.com/rlchandler/atelier_examples/tree/main/story_driver) | The same composition, with the loop handed to `Atelier.Engine.Driver` |
| [`launch_graph`](https://github.com/rlchandler/atelier_examples/tree/main/launch_graph) | An eight-agent graph: fan-out, a conditional branch, a join, repair and an approval gate |
| [`hello_runner`](https://github.com/rlchandler/atelier_examples/tree/main/hello_runner) | `hello_agent`'s agent run from a project with no database |

The snippets below come from `hello_agent`.

### Defining a tool

The tool's *contract* (the name and schema the model sees) is data in
Atelier's catalog. Its *code* is a module in your app. `inputs/0` and
`output/0` say what the code reads and returns, and Atelier checks them against
the contract before it publishes.

```elixir
defmodule HelloAgent.Tools.Clock do
  @behaviour Atelier.Tool

  @impl true
  def name, do: "clock"

  @impl true
  def inputs, do: []

  @impl true
  def output, do: %{"type" => "string", "description" => "The current UTC time, ISO 8601."}

  @impl true
  def run(_args, _context) do
    {:ok, DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}
  end
end
```

### Bringing agents into the database

Import your first agents in a migration, so that every database starts out
identical. From then on the database is the source of truth: edits happen in
the builder and go through review.

```elixir
defmodule HelloAgent.Repo.Migrations.ImportHello do
  use Ecto.Migration

  def up do
    Atelier.Migration.import_tools([
      %{
        name: "clock",
        description: "The current time, in UTC.",
        input_schema: %{"type" => "object", "properties" => %{}},
        output: %{"type" => "string", "description" => "The current UTC time, ISO 8601."},
        side_effect_free: true
      }
    ])

    Atelier.Migration.import_definitions([
      %{
        agent_key: "hello",
        name: "Hello",
        system_prompt: """
        You are a cheerful greeter. The person you are talking to is called {{name}}.
        Greet them by name, then tell them the current time using the clock tool.
        """,
        context_variables: [%{name: "name", required: true, description: "Who to greet."}],
        tools: ["clock"],
        model: %{"provider" => "anthropic", "model" => "claude-haiku-5-5"}
      }
    ])
  end

  def down do
    Atelier.Migration.remove_definitions(["hello"])
    Atelier.Migration.remove_tools(["clock"])
  end
end
```

You can also import a whole bundle exported from another environment:
`Atelier.import_bundle(File.read!("priv/repo/seeds/agents.json"))`.

### Building and running an agent

`Atelier.build_agent/2` resolves the live version (from cache, then the
database), fills the prompt's variables from `context:`, binds each tool name to
your module, and returns the agent your framework runs. Running it stays in your
code.

```elixir
{:ok, agent} =
  Atelier.build_agent("hello",
    agent_id: conversation_id,
    context: %{"name" => "Ada"},
    # stream tokens and tool calls as they happen; see Atelier.Stream.subscribe/1
    stream: conversation_id
  )

state = Sagents.State.new!(%{messages: [LangChain.Message.new_user!("Hi!")]})

Sagents.Agent.execute(agent, state,
  callbacks: Sagents.Middleware.collect_callbacks(agent.middleware)
)
```

`hello_agent`'s `lib/hello_agent.ex` shows the whole loop, including handling
each result `execute/3` can return and closing the stream.

`Atelier.definition("hello")` returns the definition itself when you only want to
look at it.

### Changing an agent

Everything an application does goes through the `Atelier` module. The review
path from code:

```elixir
{:ok, draft} = Atelier.open_draft(agent, actor)
{:ok, _} = Atelier.save_draft(draft, Atelier.put_prompt(definition, "Be terse."), actor)
{:ok, cr} = Atelier.propose(agent, actor, %{title: "Be terse"})

[] = Atelier.blockers(cr, reviewer)   # what still stands in the way
{:ok, cr} = Atelier.approve(cr, reviewer)
{:ok, _} = Atelier.publish(cr, reviewer)
```

In the builder this is the draft editor, the diff and the change request screen.
In IEx, `h Atelier` is the tour: the moduledoc groups every function by what it
is for.

The other names you will write are the behaviours below, the structs you
pattern-match (`Atelier.Definition`, `Atelier.Actor`, `Atelier.Subject`),
`Atelier.Router`, and your adapter in config. Everything else is internal, and a
boundary test keeps it that way.

### Testing your agents

`Atelier.Test` carries what a test suite needs: a stub runtime that records
calls instead of spending money, draft and change-request builders,
`force_publish/2`, and assertions.

```elixir
defmodule MyApp.AgentTest do
  use MyApp.DataCase
  import Atelier.Test

  setup do
    install_stub_runtime()
    :ok
  end

  test "a terser prompt still names the tool" do
    {_agent, cr} = propose("hello", author(), &Atelier.put_prompt(&1, "Be terse."))
    {:ok, _} = approve_and_publish(cr, reviewer())

    assert Atelier.definition("hello").system_prompt == "Be terse."
  end
end
```

`use Atelier.Test.Suite` generates one ExUnit test per case in a committed
bundle, so your agent suite runs in a fresh checkout with no database and no API
keys, in the same CI step as everything else.

### Fixtures, test cases and runs

One vocabulary covers an agent, a tool or a composition (an `Atelier.Subject`):

- a **fixture** is a saved input
- a **test case** is a fixture plus assertions, and a class saying how much of
  the agent it runs (`replay`, `stubbed`, `integration`)
- a **run** is what happened when a fixture or case ran against a draft, a
  version or a composition

```elixir
subject = Atelier.Subject.agent(agent)

{:ok, fixture} =
  Atelier.create_fixture(subject, %{
    name: "asks about deploys",
    input: %{"messages" => [%{"role" => "user", "content" => "How do I roll back?"}]}
  }, actor)

{:ok, _case} =
  Atelier.create_test_case(subject, %{
    name: "mentions rollbacks",
    fixture_id: fixture.id,
    test_class: "stubbed",
    assertions: [%{"tier" => "textual", "kind" => "contains", "config" => %{"text" => "rollback"}}]
  }, actor)

{:ok, test_run} = Atelier.run_suite(subject, definition)
```

### Compositions

A composition runs several agents as one versioned unit. Each node reads and
writes shared state, gates pause for a person, and failed checks can repair in
place or rewind upstream.

```elixir
{:ok, run} = Atelier.run_composition(version, input, mode: :stubbed)
```

Add context and checks inside a node with `Atelier.Engine.Host`. Hand the loop
between nodes to `Atelier.Engine.Driver`. [docs/compositions.md](docs/compositions.md)
covers patterns, state, gates, repair and the review path.
`story_by_hand` and `story_driver` in the examples show both ways to drive one.

### Traces

Declare the fields a trace should carry from your application, turn capture on,
and each agent run is recorded under its agent and version:

```elixir
config :atelier,
  correlation: [
    conversation_id: [type: :binary_id, label: "Conversation", filter: true, index: true],
    oban_job_id: [type: :integer, column_type: :bigint, label: "Job", filter: true]
  ],
  capture: false,
  sample_rate: 1.0,
  redact: true,
  retention_days: 7
```

```elixir
# what only the process knows, set by your job runner
Atelier.Correlation.Ambient.put(oban_job_id: job.id)

Atelier.set_observability(:capture, true)   # cluster-wide, until the next restart
Atelier.traces(agent_key: "hello", filter: [conversation_id: id])

# turn a bad production answer into a fixture, with what production said as its baseline
{:ok, fixture} = Atelier.fixture_from_trace(trace, event, actor)
```

The library's migration generates the columns for your declared fields.
`Atelier.correlation_diff/0` names any you declared afterwards. Implement
`Atelier.Correlation.Links` to make a correlation value link somewhere in your
app, and `Atelier.Files` to show the files a tool wrote.

### The assistant

Every builder screen has an **Ask** button backed by an agent that reads the
page and edits on the person's behalf. It acts as the signed-in person, it
cannot approve, publish or delete, and its edits land unsaved in the form. It is
itself an Atelier agent (`atelier:assistant`), so its prompt is yours to edit.

```elixir
config :atelier, assistant: [provider: "anthropic", model: "claude-sonnet-5-5"]
```

The model is read when the migration runs. Implement
`Atelier.Assistant.Surface` to give one of your own screens the assistant.

### Running agents somewhere else

An agent that must run in a sandbox with no database access runs there with
`atelier_runner` and an adapter. It reads and writes through a runner API your
app serves (from `atelier_web`):

```elixir
# your app's router
scope "/" do
  atelier_runner_api "/atelier/api/runner"
end
```

```elixir
# your app's config
config :atelier, runner_keys: [build_pool: System.get_env("ATELIER_RUNNER_KEY")]
```

Runs, traces, suite results and the files a sandboxed tool writes all land in
your database. Runs can also stream tokens and tool calls to your PubSub with
`Atelier.Stream.subscribe/1`. [docs/remote-runner.md](https://github.com/rlchandler/atelier/blob/main/docs/remote-runner.md)
is the guide, and `hello_runner` in the examples is the smallest one.

### Optional behaviours

Everything beyond tools has a shipped default. These are the behaviours you
implement when a default does not fit:

| Behaviour | When you would implement it |
|---|---|
| `Atelier.Tool` | **always**, one per tool |
| `Atelier.Runtime` | to support another agent framework. Both shipped adapters pass `Atelier.Test.RuntimeConformance` |
| `Atelier.Tools.Registry` | tools discovered some way other than a list of modules |
| `Atelier.Middleware.Registry` | middleware discovered some way other than `config :atelier, middleware:` |
| `Atelier.Context.Registry` | to declare which context variables each call site supplies, so publishing refuses a prompt that asks for one it cannot get |
| `Atelier.Engine.Host` | to add context, options, checks or events inside a composition node |
| `Atelier.Engine.Driver` | to drive a composition's loop: `use` it and implement the decisions |
| `Atelier.Files` | to show the files a tool wrote in a trace or run |

### Mix tasks

```
mix atelier.snapshot --out FILE     freeze this database as one bundle
mix atelier.snapshot --agent KEY    one agent, with the contracts it names
mix atelier.snapshot --composition K one composition, with the agents its nodes pin
mix atelier.import FILE             read a bundle in; --on-conflict skip|draft
mix atelier.test [--live]           every agent, tool and composition suite
mix atelier.test --agent KEY        one subject; also --tool NAME, --composition KEY
mix atelier.pull --from NAME        bring definitions from another environment
mix atelier.push --to NAME          send one there, where it lands as a draft
```

Neither `import` nor `pull` publishes. A change reaches production through a
change request, however it arrived.

### Configuration

| Key | Default | What it does |
|---|---|---|
| `repo` | (required) | your `Ecto.Repo`: Postgres, or SQLite through `ecto_sqlite3` ([docs/sqlite.md](https://github.com/rlchandler/atelier/blob/main/docs/sqlite.md)) |
| `pubsub` | (required) | your `Phoenix.PubSub` |
| `runtime` | (required to run) | your adapter: `Atelier.Runtime.Sagents` or `Atelier.Runtime.LangChain` |
| `providers` | `[]` | how to reach each provider: module, credential, endpoint |
| `tools` | `[]` | the modules implementing `Atelier.Tool` |
| `middleware` | `[]` | your own middleware, by name: `[Audit: MyApp.Audit]` |
| `tool_registry` | shipped | your `Atelier.Tools.Registry` |
| `middleware_registry` | shipped | your `Atelier.Middleware.Registry` |
| `context_registry` | `nil` | your `Atelier.Context.Registry` |
| `spend` | `true` | whether this node may call a provider for a builder run or assistant turn: a boolean, a zero-arity function, or an MFA |
| `endpoint` | `nil` | your endpoint, to resolve the digested LiveView bundle path |
| `live_socket_js` | `"/assets/js/app.js"` | the LiveView client bundle the builder loads |
| `correlation` | `[]` | declared trace correlation fields |
| `correlation_links` | `nil` | your `Atelier.Correlation.Links` |
| `files` | `nil` | your `Atelier.Files` |
| `capture` | `false` | whether traces are recorded |
| `sample_rate` | `1.0` | the fraction of traces kept |
| `redact` | `true` | mark secret-looking values in captured payloads |
| `retention_days` | `7` | how long `Atelier.prune_traces/1` keeps a trace |
| `only_kinds`, `only_correlation` | `nil` | capture allowlists, for debugging one thing in production |
| `collector_high_water` | `5000` | buffered trace events before the collector sheds |
| `assistant` | `[]` | the assistant's `[provider:, model:]`; unset disables the Ask panel |
| `quarantine_flips` | `3` | flip-flops before a flaky test case is quarantined |
| `quarantine_max_age_days` | `30` | how long a case may stay quarantined |
| `cassette_cadence` | `:weekly` | how often recordings refresh |
| `budget_cap` | `nil` | cost ceiling per suite run |
| `transfer_key` | `nil` | this environment's inbound transfer key; unset disables the transfer API |
| `secret_key` | `nil` | encrypts peer API keys at rest |
| `store` | `Atelier.Store.Ecto` | where the run path reads and writes; `{Atelier.Store.HTTP, base_url: ..., key: ...}` in a sandbox |
| `runner_keys` | `[]` | named keys the runner API accepts; unset disables the API |
| `runner_key_verifier` | `nil` | verifies runner tokens you issue yourself |
| `blobs` | `Atelier.Blobs.Database` | where uploaded file bytes are kept |
| `max_file_bytes` | `10_000_000` | the largest file a runner may upload |
| `definition_ttl` | `30_000` | with a remote store, how long a resolved definition is cached (ms) |
| `sync_interval` | `definition_ttl` | with a remote store, how often observability switches are copied (ms) |
| `stream_socket` | `nil` | in a sandbox: stream over the host's runner socket (needs `slipstream`) |
| `stream_fallback` | `true` | send stream batches over the runner API when the socket cannot |
| `stream_buffer` | `2000` | stream events held while a runner cannot send |
| `stream_result_bytes` | `16384` | how much of a tool result a stream event carries |
| `stream_rate_limit` | `2000` | stream events per second accepted from one runner |

Every threshold is configuration, not a constant: your traffic, costs and
tolerance for flakiness will not match anyone else's.

## Contributing

Contributions are welcome: bug reports, documentation fixes and pull requests.
For anything larger than a small fix, please open an issue first so we can agree
on the approach before you write the code.

### Development setup

The toolchain is pinned in `.tool-versions` (Elixir 1.19.2 on OTP 28.2). The
suite needs Postgres. It connects as `PGUSER`/`PGPASSWORD`/`PGHOST`, falling
back to your local user, or reads a gitignored `config/test_local.exs`.

```bash
git clone https://github.com/rlchandler/atelier.git
cd atelier
mix setup          # deps.get, and create the test database
mix test
ATELIER_DB=sqlite mix test   # the same suite on SQLite
```

### Working across packages

By default each package pulls its Atelier siblings from git `main`, not from
your local checkouts. If your change touches more than one package, clone the
repositories side by side and set `ATELIER_DEPS=path`:

```bash
ls ..   # atelier  atelier_runner  atelier_spec  atelier_web  ...
ATELIER_DEPS=path mix test
```

CI does the same. For each sibling it checks out the branch with the same name
as yours if one exists, and `main` otherwise. A change spanning several
repositories should therefore use the same branch name in each.

### Before you open a pull request

```bash
mix precommit
```

That is what CI runs: compile with warnings as errors, drop unused deps from `mix.lock`,
check formatting (run `mix format` to fix it), and run the tests. CI runs it on
both Postgres and SQLite.

Some rules the code is built under, enforced by tests:

- **`Atelier` is the only public facade.** `Atelier.API` lists the modules a
  host may name. Adding a public module means adding it there and to the doc
  groups in `mix.exs`.
- **Nothing in `lib/` references a host application.** Everything host-specific
  arrives through config and behaviours.
- **No direct publish path.** Production changes go through a change request.
- **Thresholds are configuration**, never constants.
- **This README is tested.** The config keys, modules, migration version and mix
  tasks it names must exist.

[docs/onboarding.md](https://github.com/rlchandler/atelier/blob/main/docs/onboarding.md) is the module-by-module map of the
internals, and `ATELIER_INTERNAL_DOCS=1 mix docs` builds docs that include them.
`AUDIT.md` lists known open issues.

## License

Atelier is licensed under the [Apache License, Version 2.0](https://github.com/rlchandler/atelier/blob/main/LICENSE).

Unless you explicitly state otherwise, any contribution you intentionally submit
for inclusion in this work is licensed as above, without any additional terms or
conditions.

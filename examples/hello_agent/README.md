# hello_agent

The smallest host Atelier has. One agent, one tool, a database, and just
enough Phoenix to put the builder's screens on a port. It exists to show
exactly what a host has to write, which is:

| File | What it is |
|---|---|
| `config/config.exs` | one `config :atelier` block: repo, pubsub, runtime, providers, and the tool list |
| `lib/hello_agent/application.ex` | `Atelier` in the supervision tree, after the repo and pubsub |
| `priv/repo/migrations/*_add_atelier.exs` | `Atelier.migrate/1` |
| `priv/repo/migrations/*_import_hello.exs` | the agent and its tool's contract, as literals |
| `lib/hello_agent/tools/clock.ex` | the tool's code — the only behaviour a host implements |
| `lib/hello_agent.ex` | build the agent by key, run it through the framework |
| `lib/hello_agent_web/live/greet_live.ex` | the page that runs it: a name in, a greeting out, a link to the trace |
| `priv/repo/migrations/*_import_story.exs` | a two-node composition and its agents, written out with `Atelier.Migration.import_compositions/2` |
| `lib/hello_agent/story.ex` | drives the composition: start, advance to the gate, approve, advance to the end |
| `lib/hello_agent_web/live/story_live.ex` | the page that runs it: a topic in, an outline, an approval, a story |
| `lib/hello_agent/story_driver.ex` | the same composition through `Atelier.Engine.Driver`: the callbacks, with the loop left to the library |
| `lib/hello_agent/stories.ex` | the host's record of each request — the row a real host would have — which the driver re-reads and asks about approval |
| `lib/hello_agent_web/live/story_driver_live.ex` | the same page as `/story`, calling `drive/1` instead of the loop |
| `lib/hello_agent_web/router.ex` | `use Atelier.Router` and one `atelier "/atelier"` line |
| `lib/hello_agent_web/plugs/actor.ex` | who is at the keyboard, as an `Atelier.Actor` — authentication is the host's |
| `lib/hello_agent_web/endpoint.ex` | an ordinary Phoenix endpoint; nothing in it is for the library |
| `assets/js/app.js` | the LiveView client the builder's pages load |

Everything else — resolving the live version, filling `{{name}}`, binding
`clock` to its module, capturing a trace — is the library's.

## Run it

You need Postgres reachable as your local user (or set `PGUSER`, `PGPASSWORD`,
or `DATABASE_URL`) and a key for the agent's provider. The agent uses grok; put
the key in `config/dev_local.exs`, which is gitignored:

```elixir
import Config
config :atelier, providers: [grok: [api_key: "xai-..."]]
```

or set `GROK_API_KEY` in the environment. Then:

```bash
mix setup
mix test                          # proves the wiring without a provider
mix phx.server                    # http://localhost:4401 — greet somebody
mix hello Ada                     # the same, from the shell
```

Three pages, kept separate because they are different things a host does:

- **`/greet`** runs one agent. A name goes in, the agent runs through the
  framework, and the reply comes back with a link to its trace.
- **`/story`** runs a composition. A topic goes in, the `Outline` node runs, and
  the run parks at the `Write` node's gate until you approve the outline.
  Then the story arrives, with a link to the builder's traces showing each
  node, what it was handed, and what it answered. The loop — advance, park,
  approve, advance — is written out in `HelloAgent.Story`.
- **`/story-driver`** is the same page and the same composition, with the loop
  handed to `Atelier.Engine.Driver`. `HelloAgent.StoryDriver` implements the
  callbacks — which run a request is, whether it was approved, what to write
  on it at the gate and the end — and one `drive/2` call does the rest, on a
  new request and again after the approval. Read the two modules side by
  side: that is the whole difference.

The builder is at `/atelier`.

There is no sign-in: `HelloAgentWeb.Plugs.Actor` names everyone "developer"
with every permission, and dev config lets that person approve their own
change request. A real host puts its own authentication in the pipeline and
builds the actor from the signed-in user; the library never asks who someone
is, only what they may do.

With the key in place, the builder's runs are live too: open the agent,
start a draft, run it against a fixture. `mix hello` runs with capture on, so
the trace of each greeting appears under the agent.

To use another provider, change the agent's `model` in the import migration
— `%{"provider" => "anthropic", "model" => "claude-haiku-4-5-20251001"}` with
`ANTHROPIC_API_KEY` set, or `%{"provider" => "ollama", "model" => "llama3.2"}`
for a local model — and run `mix ecto.reset`. Or publish the change from the
builder, which is what it is for.

## What to read next

`lib/hello_agent.ex` is the whole integration. The migration is the shape of
every agent you will ever import. `mix ecto.reset` puts the database back to
what the migration says, which is the only time anything in this directory
decides what the agent is — after that, the database does.

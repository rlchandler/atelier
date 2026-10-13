defmodule Atelier do
  @moduledoc """
  Versioned agent definitions: edit a prompt, test it, review the change,
  publish it without a deploy, roll it back.

  **This module is the API.** A host application should be able to write its
  whole integration naming `Atelier` and nothing else. Where that is
  impossible — the behaviour each tool implements, structs you pattern-match —
  the exceptions are listed under "The names you still have to know".

  ## Setting up

      # supervision tree
      children = [MyApp.Repo, {Phoenix.PubSub, name: MyApp.PubSub}, Atelier]

      # a migration
      def up, do: Atelier.migrate(to: 26)
      def down, do: Atelier.migrate(down_to: 0)

      # a router
      use Atelier.Router
      atelier "/agents"

  and one config block naming the repo, the pubsub, the runtime, the providers
  you reach, and the tools you wrote:

      config :atelier,
        repo: MyApp.Repo,
        pubsub: MyApp.PubSub,
        runtime: Atelier.Runtime.Sagents,
        providers: [
          anthropic: [
            module: LangChain.ChatModels.ChatAnthropic,
            api_key: {:system, "ANTHROPIC_API_KEY"}
          ]
        ],
        tools: [MyApp.Tools.Weather]

  A tool is a module implementing `Atelier.Tool`; listing it is what registers
  it. Nothing else has to be implemented to build and run an agent.

  ## How things are named here

  Two rules, held everywhere, so a name you have not read before is still a
  name you can guess:

    * **A singular noun fetches one thing and returns `nil` when there is
      none** — `agent/1`, `composition/1`, `run/1`, `trace/1`, `fixture/1`, `tool/1`.
      A `!` variant raises instead where one exists.
    * **A plural noun lists them** — `agents/1`, `compositions/0`, `runs/2`.

  There is no `get_` anywhere on this module. The contexts behind it use
  `get/1` and `get_agent_by_key/1`, because there the word distinguishes a
  query from the other things a context does; out here everything is a query or
  a write, so the prefix would be on half the API and would tell you nothing.

  Verbs are used where something happens rather than being read: `create_*`
  writes a row, `new_*` builds a value and writes nothing, and the rest say what
  they do — `publish/3`, `approve/3`, `advance_composition/2`.

  ## What you can do here

  Grouped by what you are trying to do, because sixty functions in alphabetical
  order is a list rather than an API.

  ### Reading agents

  `agents/1`, `agent/1`, `agent!/1`, `definition/2`, `definition!/2`,
  `published_definition/1`, `published_version/1`, `versions/1`, `version/2`,
  `invalidate/1`, `invalidate_all/0`.

  `definition/2` is the everyday one and the one production calls: it answers
  *"what should this agent run"* from cache, then the database, then this node's
  last-known copy, and then a `:fallback` if you gave it one. Without one it
  raises rather than running something nobody published.
  `published_definition/1` asks the narrower question — *"what has this database
  published"* — and returns `nil` when the answer is nothing.

  ### Editing

  `draft/1`, `draft_definition/1`, `draft_holder/1`, `open_draft/3`,
  `save_draft/3`, `discard_draft/2`.

  One draft per agent, held by whoever opened it. `draft_holder/1` says who,
  and nothing stops somebody else taking it over — a lock nobody can clear is
  worse than a collision you can see, so this makes the collision visible
  rather than preventing it.

  ### Shipping

  `propose/3`, `change_requests/2`, `change_request/1`, `approve/3`,
  `request_changes/3`, `comment/3`, `withdraw/2`, `blockers/2`, `publish/3`,
  `break_glass/4`, `rollback/4`, `activations/1`, `activation_history/1`.

  Nothing publishes directly. An edit becomes a draft, a draft becomes a change
  request, and somebody other than its author approves it — `break_glass/4` is
  the only way past that, and it is permanently recorded.

  ### Running

  `run/4` executes, `run/1` fetches one that already ran. Then `runs/2`,
  `batch/4`, `fork/3`, `children/1`, `siblings/1`, `compare/2`, `review/2`,
  `run_refusal/3`, `build_agent/2`, `modes/0`, `supports?/1`, `request/3`,
  `system_prompt/2`, `system_prompt_leniently/2`.

  `build_agent/2` hands back the agent struct your runtime builds — a
  `%Sagents.Agent{}` under the shipped adapter — so a host that wants to run one
  its own way can, without reassembling it from parts and getting it subtly
  wrong.

  ### Fixtures and tests

  `fixtures/1`, `fixture/1`, `create_fixture/1`, `update_fixture/2`,
  `delete_fixture/1`, `fixture_from_interaction/2`, `test_cases/2`,
  `test_case/1`, `tool_cases/1`, `test_cases_by_class/2`, `blocking_cases/1`,
  `create_test_case/1`, `update_test_case/2`, `retire_test_case/2`,
  `promote_run/2`, `suite_revision/1`, `run_suite/3`, `run_tool_suite/1`.

  ### Tools and middleware

  `tools/0`, `tool/1`, `tool_versions/1`, `upsert_tool/1`, `invoke_tool/3`,
  `tool_fulfilment/1`, `tool_implemented?/1`, `tool_implementation/1`,
  `unimplemented_tools/1`, `unfulfilled_tools/1`, `not_invocable/1`,
  `invocable?/1`, `mcp_tools/0`, `reconcile_tools/0`.

  `middleware/0`, `middleware_contract/1`, `middleware_versions/1`,
  `upsert_middleware/1`, `middleware_implemented?/1`,
  `middleware_implementation/1`, `unimplemented_middleware/1`,
  `middleware_names/1`.

  ### Compositions

  `compositions/0`, `composition/1`, `composition_versions/1`,
  `composition_version/1`, `create_composition/4`,
  `create_composition_version/3`, `activate_composition_version/2`,
  `start_composition/3`, `ready_nodes/1`, `advance_composition/2`,
  `approve_node/3`, `run_composition/3`, `retry_composition/1`,
  `composition_runs/1`, `node_runs/1`.

  ### Environments and transfer

  `environments/0`, `environment/1`, `register_environment/1`,
  `update_environment/2`, `deactivate_environment/1`, `environment_api_key/1`,
  `serving?/0`, `valid_inbound_key?/1`, `inbound_key/0`, `envelope/2`,
  `open_envelope/1`.

  A pushed or pulled definition lands as a draft. There is no remote-publish
  call and none can be added without a change here, which is why the wire needs
  no authorization model of its own.

  ### Definitions as data

  `new_definition/1`, `new_definition!/1`, `definition_to_map/1`,
  `definition_from_map/1`, `content_hash/1`, `definition_format_version/0`,
  `prompt_assembled_at_runtime?/1`, `context_variables/1`,
  `unsatisfiable_context/1`, and the accessor pairs `definition_prompt/1` /
  `put_prompt/2`, `definition_model/1` / `put_model/2`, `definition_tools/1` /
  `put_tools/2`, `definition_middleware/1` / `put_middleware/2`.

  The accessors exist so that host code can read and edit a definition without
  pattern-matching the struct, which is the difference between one name to learn
  and two.

  ### Actors

  `actor/2`, `anonymous_actor/0`, `can?/2`, `identified?/1`, `permissions/0`,
  `remember_actor/1`, `actor_label/1`, `actor_labels/1`.

  ### Bundles

  `export_bundle/1`, `bundle/2`, `import_bundle/2`, `decode_export/1`,
  `export_changed?/2`. One format for a backup, a restore, a migration's
  initial import, and a transfer between environments.

  ## The names you still have to know

  One behaviour you write for each tool: `Atelier.Tool`.

  Four you may implement when the shipped defaults do not fit, because
  `@behaviour` names a module and hiding it behind an alias would hide the
  compiler's "function required by behaviour X is not implemented" message
  too — one of the most useful things a host gets: `Atelier.Runtime` (shipped
  as `Atelier.Runtime.Sagents`), `Atelier.Tools.Registry` and
  `Atelier.Middleware.Registry` (shipped, reading `config :atelier, tools:`
  and `middleware:`), and `Atelier.Context.Registry` (optional, for the
  publish gate on context variables).

  Two structs, because a pattern match names its module and Elixir has no
  mechanism to change that: `Atelier.Definition` and `Atelier.Actor`.

  One macro module, because a router macro has to be imported into a router:
  `Atelier.Router`.

  And `Atelier.Runtime.Sagents`, which you name in config, and may call
  `build/2` on directly if you want the agent without the run.

  Everything else in the library is internal. It is documented — see
  `mix docs.internal` — but a host naming it is a host coupled to something that
  will move.

  ## Testing

  Test helpers live in `Atelier.Test`: stub runtimes, draft and fixture
  builders, `force_publish/2`, assertions. They ship in this package and are
  loaded in every environment, the same way `Phoenix.ConnTest` is; what keeps
  them out of application code is a boundary test rather than their absence.
  """

  alias Atelier.Activations
  alias Atelier.Actor
  alias Atelier.Actors
  alias Atelier.Compositions
  alias Atelier.Engine
  alias Atelier.Patterns
  alias Atelier.ChangeRequests
  alias Atelier.Config
  alias Atelier.Context
  alias Atelier.Correlation
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Drafts
  alias Atelier.Environments
  alias Atelier.Export
  alias Atelier.Fixtures
  alias Atelier.Middleware
  alias Atelier.Migration
  alias Atelier.Publish
  alias Atelier.Request
  alias Atelier.Resolver
  alias Atelier.Runs
  alias Atelier.Runtime
  alias Atelier.Schema
  alias Atelier.Tests
  alias Atelier.Tools
  alias Atelier.Traces
  alias Atelier.Observability
  alias Atelier.Transfer

  # ── Setting up ─────────────────────────────────────────────────────────────

  @doc """
  Child spec for the supervision tree.

      children = [MyApp.Repo, {Phoenix.PubSub, name: MyApp.PubSub}, Atelier]

  What it starts is the cache invalidator: the subscriber that drops a node's
  cached definition when another node publishes one. Add it after the repo and
  the pubsub, both of which it needs.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts \\ []), do: Atelier.Supervisor.child_spec(opts)

  @doc """
  Run the library's migrations, from a host migration file.

      def up, do: Atelier.migrate(to: 26)
      def down, do: Atelier.migrate(down_to: 0)

  Versioned rather than one big schema, so a host upgrading the package gets a
  migration to run rather than a diff to reconstruct. `Atelier.Migration`
  documents what each version does; `current_migration_version/0` is the newest.
  """
  @spec migrate(keyword()) :: :ok
  def migrate(opts) do
    case {Keyword.fetch(opts, :to), Keyword.fetch(opts, :down_to)} do
      {{:ok, version}, :error} -> Migration.up(version: version)
      {:error, {:ok, version}} -> Migration.down(version: version)
      _ -> raise ArgumentError, "migrate/1 takes exactly one of :to or :down_to"
    end
  end

  @doc "The newest migration version this package ships."
  @spec current_migration_version() :: pos_integer()
  defdelegate current_migration_version(), to: Migration, as: :current_version

  @doc "The migration version this database is at."
  @spec migrated_version(keyword()) :: non_neg_integer()
  defdelegate migrated_version(opts \\ []), to: Migration

  # ── Reading agents ─────────────────────────────────────────────────────────

  @doc "Every agent under management."
  defdelegate agents(opts \\ []), to: Definitions, as: :list_agents

  @doc "One agent by its key, or `nil`."
  def agent(key) when is_binary(key), do: Definitions.get_agent_by_key(key)
  def agent(%Schema.ChangeRequest{} = change_request), do: ChangeRequests.agent(change_request)

  @doc "One agent by its key, raising when there is none."
  def agent!(key) when is_binary(key) do
    agent(key) || raise ArgumentError, "no agent with key #{inspect(key)}"
  end

  @doc """
  The definition this agent should run.

  Cache first, then the database, then this node's last-known copy, then a
  `:fallback` you supply. It always returns a definition — an agent that cannot
  be resolved is an outage, and this library's job is to not be the cause of one.

  `composition: "key"` asks instead for the version that composition's live
  version pins for this agent, so a node changes when the composition is
  republished rather than when the node's agent is. A composition without that
  node falls through to the agent's own live definition.
  """
  @spec definition(String.t(), keyword()) :: Definition.t()
  defdelegate definition(agent_key, opts \\ []), to: Resolver, as: :resolve

  @doc "Like `definition/2`, skipping the cache."
  @spec definition!(String.t(), keyword()) :: Definition.t()
  defdelegate definition!(agent_key, opts \\ []), to: Resolver, as: :resolve_uncached

  @doc """
  The definition this database has published for an agent, or `nil`.

  Narrower than `definition/2` on purpose: no cache, no file fallback, no
  code fallback. `nil` means nothing is published, which is a real answer.
  """
  @spec published_definition(String.t()) :: Definition.t() | nil
  def published_definition(agent_key) when is_binary(agent_key) do
    case Definitions.active_definition(agent_key) do
      {:ok, definition, _version} -> definition
      {:error, _reason} -> nil
    end
  end

  @doc "The version record behind `published_definition/1`, or `nil`."
  @spec published_version(String.t()) :: Schema.Version.t() | nil
  def published_version(agent_key) when is_binary(agent_key) do
    case Definitions.active_definition(agent_key) do
      {:ok, _definition, version} -> version
      {:error, _reason} -> nil
    end
  end

  @doc "Every version of an agent, newest first."
  defdelegate versions(agent), to: Definitions

  @doc "One version of an agent by number, or `nil`."
  defdelegate version(agent_key, number), to: Definitions, as: :get_version

  @doc "Drop this node's cached definition for an agent, and tell the others to."
  defdelegate invalidate(agent_key), to: Resolver

  @doc "Drop every cached definition on this node."
  defdelegate invalidate_all(), to: Resolver

  # ── Editing ────────────────────────────────────────────────────────────────

  @doc "The open draft for an agent, or `nil`."
  defdelegate draft(agent), to: Drafts, as: :get

  @doc "The draft's definition, or an error when there is no draft."
  defdelegate draft_definition(agent), to: Drafts, as: :definition

  @doc "Who opened the draft and when, or `nil`."
  defdelegate draft_holder(agent), to: Drafts, as: :holder

  @doc """
  Open a draft on an agent, seeded from what is published.

  Needs `:draft` permission. Returns the existing draft when there is one —
  opening is not taking, and a second person opening a draft joins the first
  rather than displacing them.
  """
  defdelegate open_draft(agent, actor, opts \\ []), to: Drafts, as: :open

  @doc "Write a new definition into an open draft. Needs `:draft` permission."
  defdelegate save_draft(version, definition, actor), to: Drafts, as: :update

  @doc "Throw the draft away. Needs `:draft` permission."
  defdelegate discard_draft(agent, actor), to: Drafts, as: :discard

  # ── Shipping ───────────────────────────────────────────────────────────────

  @doc "Turn an agent's draft into a change request for review."
  defdelegate propose(agent_or_composition, actor, attrs), to: ChangeRequests, as: :open

  @doc "Every change request for an agent."
  defdelegate change_requests(agent_key, opts \\ []), to: ChangeRequests, as: :list

  @doc "One change request by id, or `nil`."
  defdelegate change_request(id), to: ChangeRequests, as: :get

  @doc "The events on a change request, oldest first."
  defdelegate change_request_events(change_request), to: ChangeRequests, as: :events

  @doc "Approve a change request. The author cannot approve their own."
  defdelegate approve(change_request, actor, note \\ nil), to: ChangeRequests

  @doc "Whether a change request has a live approval."
  defdelegate approved?(change_request), to: ChangeRequests

  @doc "A change request's status as it stands, which is not always the one stored."
  defdelegate change_request_status(change_request), to: ChangeRequests, as: :status

  @doc "The approval events on a change request."
  defdelegate approvals(change_request), to: ChangeRequests

  @doc "Approvals invalidated by a later edit."
  defdelegate stale_approvals(change_request), to: ChangeRequests

  @doc "Whether the change request's content has moved since it was approved."
  defdelegate stale?(change_request), to: ChangeRequests

  @doc "Send a change request back with a reason."
  defdelegate request_changes(change_request, actor, note), to: ChangeRequests

  @doc "Leave a comment on a change request."
  defdelegate comment(change_request, actor, body), to: ChangeRequests

  @doc "Withdraw a change request."
  defdelegate withdraw(change_request, actor), to: ChangeRequests

  @doc """
  Everything standing between a change request and publication.

  Each entry is a reason, and each reason is a thing somebody can fix: no
  approval, a stale approval, an unimplemented tool, a context variable nothing
  supplies, a required test that has not passed.
  """
  defdelegate blockers(change_request, actor), to: ChangeRequests

  @doc "What else a change request touches: the tools and compositions in its blast radius."
  defdelegate blast_radius(change_request), to: ChangeRequests

  @doc "The definition a change request would publish."
  defdelegate candidate_definition(change_request), to: ChangeRequests

  @doc "The content hash of the definition a change request would publish."
  defdelegate candidate_hash(change_request), to: ChangeRequests

  @doc "The prompt diff a reviewer sees."
  defdelegate review_diff(change_request), to: ChangeRequests

  @doc "Whether the change request's required tests have passed."
  defdelegate required_tests_pass?(change_request), to: ChangeRequests

  @doc "Attach a test run to a change request as its evidence."
  defdelegate attach_test_run(change_request, test_run_id), to: ChangeRequests

  @doc """
  Publish an approved change request.

  Refuses when `blockers/2` is non-empty. Needs `:publish` permission.
  """
  defdelegate publish(change_request, actor, opts \\ []), to: Publish

  @doc """
  Publish without an approval, recording why, permanently.

  The escape hatch for an incident. It is not a shortcut: the reason is
  required, the event is written, and it shows on the agent's history forever.
  """
  defdelegate break_glass(change_request, actor, reason, opts \\ []), to: Publish

  @doc "Make an earlier version live again."
  defdelegate rollback(agent, version, actor, opts \\ []), to: Publish

  @doc "The live activations for an agent."
  defdelegate activations(agent_key), to: Activations, as: :active

  @doc "Every activation an agent has ever had."
  defdelegate activation_history(agent_key), to: Activations, as: :history

  @doc """
  Which version a request lands on, or `nil` for the agent's default.

  Most specific scope wins, and a percentage split is stable: the same
  correlation key always lands on the same side of it, so a conversation does
  not change versions between turns.
  """
  defdelegate activated_version(agent_id, correlation \\ %{}), to: Activations, as: :resolve

  @doc "Point a share of an agent's traffic at a version."
  defdelegate activate(agent_id, version_id, opts \\ []), to: Activations

  # ── Running ────────────────────────────────────────────────────────────────

  @doc """
  Run a definition against a fixture and record what happened.

  `:mode` decides how much of the agent actually runs — `:replay` and `:stubbed`
  answer tool calls from stubs, `:integration` executes them for real and needs
  `:execute` permission. `run_refusal/3` says in advance whether a mode will be
  allowed.
  """
  defdelegate run(agent_id, definition, fixture, opts \\ []), to: Runs

  @doc "One recorded run by id, or `nil`."
  defdelegate run(id), to: Runs, as: :get

  @doc "The recorded runs for a subject — an `Atelier.Subject`, or an agent id."
  defdelegate runs(subject, opts \\ []), to: Runs, as: :list

  @doc "One suite run with its results, or `nil`."
  defdelegate test_run(id), to: Tests, as: :get_run

  @doc "The suite runs for a subject, newest first."
  defdelegate test_runs(subject, opts \\ []), to: Tests, as: :list_runs

  @doc "The most recent result per case, keyed by case id."
  defdelegate latest_results(test_cases), to: Tests

  @doc "Run a definition against several fixtures."
  defdelegate batch(agent_id, definition, fixtures, opts \\ []), to: Runs

  @doc "Re-run a recorded run against a different definition."
  defdelegate fork(run, definition, opts \\ []), to: Runs

  @doc "The runs forked from this one."
  defdelegate children(run), to: Runs

  @doc "The other runs from the same batch."
  defdelegate siblings(run), to: Runs

  @doc "What changed between two runs."
  defdelegate compare(left, right), to: Runs

  @doc "Record a human verdict on a run. Authoring: needs `:draft`."
  defdelegate review(run, attrs, actor), to: Runs

  @doc "A run's answer as plain text."
  defdelegate response_text(run), to: Schema.Run

  @doc """
  Why this definition may not be run in this mode, or `nil` when it may.

  Asked before offering the button rather than after pressing it, so a mode that
  is not allowed is not offered.
  """
  defdelegate run_refusal(definition, mode, opts \\ []), to: Runs, as: :refuse

  @doc """
  Build the agent your runtime would run, and hand it back instead of running it.

  Takes an agent key or a definition. A key resolves through `definition/2`
  — the live version, or with `composition:` the one that composition pins — which is what
  production wants; a definition builds exactly that one, which is what the
  builder wants for a draft or a candidate nothing has published yet.

      {:ok, agent} = Atelier.build_agent("support", agent_id: conversation_id,
        context: %{"customer" => name})

  `context:` fills the prompt's declared variables. The rest of the options
  are the runtime's; under the shipped adapter see
  the configured adapter's `build/2`. Under the shipped one the result is a
  `%Sagents.Agent{}` with
  the definition's model, prompt, tools and middleware already assembled —
  which is the point: production and the builder run the same agent because
  they build it the same way.
  """
  defdelegate build_agent(definition_or_key, opts \\ []), to: Runtime, as: :build

  @doc "The run modes this runtime supports."
  defdelegate modes(), to: Runtime

  @doc "Whether this runtime supports a run mode."
  defdelegate supports?(mode), to: Runtime

  @doc "Turn a definition and a context map into a request the runtime can run."
  defdelegate request(definition, context, opts \\ []), to: Request, as: :build

  @doc """
  A chat model from a model spec, for a provider call that is not an agent.

  Answered by the configured runtime adapter, which is the only thing that
  knows what a provider becomes. `{:error, :no_runtime}` when no adapter is
  configured, or when the one that is does not build models.
  """
  @spec chat_model(map(), keyword()) :: {:ok, struct()} | {:error, term()}
  def chat_model(spec, opts \\ []) when is_map(spec),
    do: Atelier.Runtime.optional(:chat_model, [spec, opts], {:error, :no_runtime})

  @doc "Render a definition's system prompt, failing on an unsatisfied variable."
  defdelegate system_prompt(definition, context), to: Request, as: :render_system

  @doc """
  Render a system prompt, keeping going past unsatisfied variables.

  Returns `{prompt, missing}`. Production renders leniently — a missing variable
  degrades a prompt, and refusing to answer degrades the product.
  """
  defdelegate system_prompt_leniently(definition, context),
    to: Request,
    as: :render_system_leniently

  # ── The assistant ──────────────────────────────────────────────────────────

  @doc """
  A chat session on a screen: `surface` is an `Atelier.Assistant.Surface`,
  `actor` who is asking. The panel holds it; `assistant_turn/3` runs a message.
  """
  defdelegate assistant_session(surface, actor), to: Atelier.Assistant, as: :new

  @doc """
  One message from the person. The reply and everything on the way to it
  arrive on the session's topic — subscribe with `assistant_subscribe/1`.
  `env` carries `assigns` and `live`, what the surface's tools need.
  """
  defdelegate assistant_turn(session, text, env), to: Atelier.Assistant, as: :turn

  @doc "Subscribe the caller to a session's events."
  defdelegate assistant_subscribe(session), to: Atelier.Assistant, as: :subscribe

  @doc "The assistant's definition: the stored `atelier:assistant`, else the baseline."
  defdelegate assistant_definition(), to: Atelier.Assistant, as: :definition

  @doc "The definition the library ships for the assistant, before v22 seeded it."
  defdelegate assistant_baseline(), to: Atelier.Assistant.Baseline, as: :definition

  @doc "The assistant's agent key."
  defdelegate assistant_key(), to: Atelier.Assistant.Baseline, as: :key

  @doc "A session with the assistant's reply on its transcript — what a panel does on `:message`."
  defdelegate assistant_reply(session, text, usage), to: Atelier.Assistant, as: :reply

  @doc """
  The surfaces the builder ships, by the screen they are for.

  They live in `atelier_web`, because a surface is what the assistant can see
  and do on one *screen* — so this asks the builder rather than listing modules
  this package does not have. `%{}` when the builder is not installed, which is
  the honest answer for a host that took the control plane alone.
  """
  @spec assistant_surfaces() :: %{atom() => module()}
  def assistant_surfaces do
    # `apply/3` rather than a direct call: the builder is a different package,
    # and naming it here would make this one fail to compile without it.
    if Atelier.Config.exports?(Atelier.Web.Assistant, :surfaces, 0),
      do: apply(Atelier.Web.Assistant, :surfaces, []),
      else: %{}
  end

  # ── Fixtures and tests ─────────────────────────────────────────────────────

  @doc "The fixtures for a subject — an `Atelier.Subject`, or an agent id — or every fixture when given `nil`."
  defdelegate fixtures(subject \\ nil), to: Fixtures, as: :list

  @doc "One fixture by id, or `nil`."
  defdelegate fixture(id), to: Fixtures, as: :get

  @doc "Create a fixture. Authoring: needs `:draft`."
  defdelegate create_fixture(attrs, actor), to: Fixtures, as: :create

  @doc "Create a fixture for a subject. Authoring: needs `:draft`."
  defdelegate create_fixture(subject, attrs, actor), to: Fixtures, as: :create

  @doc "Update a fixture. Authoring: needs `:draft`."
  defdelegate update_fixture(fixture, attrs, actor), to: Fixtures, as: :update

  @doc """
  A fixture from a captured turn, with what production answered recorded as
  a `baseline` run against it. `{:error, :no_agent}` for a trace from an agent
  this database does not have.
  """
  defdelegate fixture_from_trace(trace, event, actor, opts \\ []), to: Fixtures, as: :from_trace

  @doc "Record a captured request and response as a completed run against a fixture."
  defdelegate record_captured_run(agent, fixture, payload, opts \\ []),
    to: Runs,
    as: :record_captured

  @doc "The working copy a captured request implies: its prompt and model, as sent."
  defdelegate captured_definition(agent_key, request), to: Runs

  @doc "The active cases that run against a fixture."
  defdelegate fixture_dependents(fixture), to: Fixtures, as: :dependents

  @doc """
  Delete a fixture.

  Refused with `{:error, {:in_use, cases}}` while active cases depend on it;
  pass `retire_cases: reason` to retire them and delete anyway.
  """
  defdelegate delete_fixture(fixture, actor, opts \\ []), to: Fixtures, as: :delete

  @doc "Turn something that really happened into a fixture. Authoring: needs `:draft`."
  defdelegate fixture_from_interaction(interaction, actor, opts \\ []),
    to: Fixtures,
    as: :from_interaction

  @doc "The active test cases for a subject — an `Atelier.Subject`, or an agent id."
  defdelegate test_cases(subject, opts \\ []), to: Tests, as: :list

  @doc "One test case by id, or `nil`."
  defdelegate test_case(id), to: Tests, as: :get

  @doc "The tool cases — the ones that belong to no agent."
  defdelegate tool_cases(agent_key \\ nil), to: Tests, as: :list_tool_cases

  @doc "An agent's cases of one class: `:stubbed` or `:integration`."
  defdelegate test_cases_by_class(agent_key, class), to: Tests, as: :by_class

  @doc "The cases that block a publish when they fail."
  defdelegate blocking_cases(agent_key), to: Tests, as: :blocking

  @doc "Create a test case. Authoring: needs `:draft`."
  defdelegate create_test_case(attrs, actor), to: Tests, as: :create

  @doc "Create a test case for a subject. Authoring: needs `:draft`."
  defdelegate create_test_case(subject, attrs, actor), to: Tests, as: :create

  @doc "Update a test case. Authoring: needs `:draft`."
  defdelegate update_test_case(test_case, attrs, actor), to: Tests, as: :update

  @doc "Retire a test case, with a reason. Authoring: needs `:draft`."
  defdelegate retire_test_case(test_case, reason, actor), to: Tests, as: :retire

  @doc "Turn a run into a test case. Authoring: needs `:draft`."
  defdelegate promote_run(run, attrs, actor), to: Tests

  @doc "The current suite revision for an agent."
  defdelegate suite_revision(agent_key), to: Tests, as: :current_revision

  @doc """
  Run a subject's suite against a definition — or, with `case_ids:`, a
  selection of it, recorded as partial.

  Sequential and budget-checked before anything runs: a suite that discovers it
  is over budget halfway through has already spent the money.
  """
  defdelegate run_suite(subject, definition, opts \\ []), to: Tests.Runner

  @doc "Run every tool case."
  defdelegate run_tool_suite(opts \\ []), to: Tests.Runner

  @doc "How much this suite would cost to run, before running it."
  defdelegate suite_estimate(test_cases, opts \\ []), to: Tests.Budget, as: :estimate

  @doc "Whether an estimate is within the configured cap."
  defdelegate within_budget?(estimate), to: Tests.Budget, as: :check

  @doc "An over-budget estimate, in a sentence a person can act on."
  defdelegate explain_budget(over), to: Tests.Budget, as: :explain

  @doc "Record a run as a case's cassette, for replay with no provider and no key."
  defdelegate record_cassette(test_case, run, actor), to: Tests.Cassette, as: :record

  @doc "Accept a re-recorded cassette that was held for review. Needs `:draft`."
  defdelegate approve_cassette(test_case, run, actor), to: Tests.Cassette, as: :approve

  @doc "Whether a cassette was recorded against a model the case no longer names."
  defdelegate cassette_stale?(test_case, model), to: Tests.Cassette, as: :stale?

  @doc "Whether a case has a cassette that can be replayed."
  defdelegate cassette_playable?(test_case), to: Tests.Cassette, as: :playable?

  @doc "Quarantine the cases that flip between pass and fail, and release the ones that settled."
  defdelegate sweep_quarantine(agent_key), to: Tests.Quarantine, as: :sweep

  @doc "Whether a case flips often enough to be untrustworthy."
  defdelegate flapping?(test_case, flips \\ nil), to: Tests.Quarantine

  @doc "Cases that have been quarantined longer than the grace period."
  defdelegate overdue_quarantine(agent_key), to: Tests.Quarantine, as: :overdue

  @doc "Quarantine a case by hand, with a reason. Authoring: needs `:draft`."
  defdelegate quarantine_test_case(test_case, reason, actor), to: Tests, as: :quarantine

  @doc "Take a case out of quarantine. Authoring: needs `:draft`."
  defdelegate release_from_quarantine(test_case, actor), to: Tests.Quarantine, as: :release

  @doc "Evaluate one assertion against a run."
  defdelegate evaluate_assertion(assertion, run), to: Tests.Assertion, as: :evaluate

  @doc "Whether an assertion is well-formed."
  defdelegate validate_assertion(assertion), to: Tests.Assertion, as: :validate

  @doc "The assertion tiers this library evaluates."
  defdelegate assertion_tiers(), to: Tests.Assertion, as: :tiers

  @doc "The assertion kinds within a tier."
  defdelegate assertion_kinds(tier), to: Tests.Assertion, as: :kinds

  @doc "The classes a case may be: `replay`, `stubbed`, `integration`."
  defdelegate case_classes(), to: Schema.TestCase, as: :classes

  @doc "How a test case runs: `:replay`, `:stubbed`, or `:integration`."
  defdelegate case_run_mode(test_case), to: Schema.TestCase, as: :run_mode

  @doc "Whether a case executes tools for real."
  defdelegate integration_case?(test_case), to: Schema.TestCase, as: :integration?

  @doc "Whether a case blocks a publish when it fails."
  defdelegate blocking_case?(test_case), to: Schema.TestCase, as: :blocking?

  @doc """
  Whether a suite result clears the way for a publish.

  False when a required case failed or could not be evaluated — "we did not
  check" is not "it passed".
  """
  defdelegate suite_publishable?(test_run), to: Schema.TestRun, as: :publishable?

  # ── Traces ─────────────────────────────────────────────────────────────────

  @doc """
  Captured traces, newest first.

  Options: `:agent_key`, `:kind`, `:status`, `:since`, `:limit`, and
  `:filter`, a keyword over declared correlation fields.
  """
  defdelegate traces(opts \\ []), to: Traces, as: :list

  @doc "One trace by id, or `nil`."
  defdelegate trace(id), to: Traces, as: :get

  @doc "A trace's events, in order."
  defdelegate trace_events(trace_id), to: Traces, as: :events

  @doc "One trace event by id, or `nil`."
  defdelegate trace_event(id), to: Traces, as: :get_event

  @doc "The distinct trace kinds present."
  defdelegate trace_kinds(opts \\ []), to: Traces, as: :kinds

  @doc "The traces a trace delegated to."
  defdelegate child_traces(trace_id), to: Traces

  @doc "A trace's token usage, its delegates' apart, and the total."
  defdelegate trace_usage(trace), to: Traces, as: :usage_with_delegates

  @doc "A trace and its events as a JSON-safe map."
  defdelegate export_trace(trace_id), to: Traces, as: :export

  @doc """
  Write every buffered trace event now.

  Capture is buffered and written on a short timer, which a long-running node
  never notices. A script or a Mix task that runs one agent and exits does:
  the VM halts before the timer fires, and the trace stops mid-run. Call this
  before exiting.
  """
  defdelegate flush_traces(), to: Traces.Collector, as: :flush

  @doc "Delete traces older than `days`. When this runs is the host's."
  defdelegate prune_traces(days), to: Traces, as: :prune

  @doc """
  A SQLite Repo's `after_connect`, so pruned traces free disk space:

      config :my_app, MyApp.Repo, after_connect: {Atelier, :sqlite_after_connect, []}

  Makes a new, empty database one with `auto_vacuum = INCREMENTAL`, and writes
  nothing on any other. See `docs/sqlite.md`.
  """
  defdelegate sqlite_after_connect(conn), to: Atelier.Dialect.SQLite, as: :after_connect

  @doc "A trace's events regrouped into model turns, causally ordered."
  defdelegate trace_timeline(events), to: Traces.Timeline, as: :build

  @doc "A trace's wall-clock duration in milliseconds, or `nil` while running."
  defdelegate trace_duration_ms(trace), to: Schema.Trace, as: :duration_ms

  @doc "A captured payload rendered for reading."
  defdelegate format_payload(value), to: Traces.PayloadFormatter, as: :format

  @doc "A captured payload as real JSON."
  defdelegate raw_payload(value), to: Traces.PayloadFormatter, as: :raw

  @doc "The observability middleware entry for an agent, or `[]` when capture is off."
  defdelegate observability_middleware(opts \\ []), to: Observability, as: :middleware

  @doc "Whether a trace with this correlation would be captured."
  defdelegate capture_traces?(opts \\ []), to: Observability, as: :capture?

  @doc "The observability switches a running node may change."
  defdelegate observability_switches(), to: Observability, as: :mutable

  @doc "One observability switch's current value."
  defdelegate observability_setting(key), to: Observability, as: :setting

  @doc "Every observability switch, with its value and where it came from."
  defdelegate observability_settings(), to: Observability, as: :settings

  @doc "Override an observability switch at runtime, cluster-wide."
  defdelegate set_observability(key, value), to: Observability, as: :set

  @doc "Drop every runtime observability override."
  defdelegate reset_observability(), to: Observability, as: :reset_overrides

  @doc "Declared correlation fields the traces table has no column for yet."
  defdelegate correlation_diff(opts \\ []), to: Migration, as: :correlation_diff

  @doc "Where a correlation value leads, per the host's `Atelier.Correlation.Links`."
  defdelegate correlation_href(field, value), to: Correlation, as: :href

  # ── Tools ──────────────────────────────────────────────────────────────────

  @doc "Every tool contract."
  defdelegate tools(), to: Tools, as: :list

  @doc "One tool contract by name, or `nil`."
  defdelegate tool(name), to: Tools, as: :get

  @doc "Every version of a tool contract."
  defdelegate tool_versions(name), to: Tools, as: :versions

  @doc "Create or amend a tool contract. Authoring: needs `:draft`."
  defdelegate upsert_tool(attrs, actor), to: Tools, as: :upsert

  @doc "Call a tool for real, through the host's registry."
  defdelegate invoke_tool(name, args, context), to: Tools, as: :invoke

  @doc "Whether the host has code behind this contract."
  defdelegate tool_implemented?(name), to: Tools, as: :implemented?

  @doc "The module implementing a tool, or `nil`."
  defdelegate tool_implementation(name), to: Tools, as: :implementation

  @doc "Every tool name this node has code for."
  defdelegate tool_implementations(), to: Tools, as: :implementations

  @doc """
  What the implementation of a tool declares it fulfils, or `nil`.

  `%{inputs: [...], output: %{...}}` from the module's `inputs/0` and
  `output/0`; nil when nothing implements the name or the implementation
  declares nothing.
  """
  defdelegate tool_declaration(name), to: Tools, as: :declaration

  @doc """
  Modules listed under `config :atelier, tools:` that cannot serve as tools.

  Empty when every listed module implements `Atelier.Tool` under a name no
  other module claims. For a host's own test: a module that is listed and not
  loadable is a tool that looks registered and is not.
  """
  defdelegate tool_problems(), to: Tools.Modules, as: :problems

  @doc "Whether the code behind a contract matches it."
  defdelegate tool_fulfilment(contract), to: Tools, as: :fulfilment

  @doc "Whether a tool can be invoked at all."
  defdelegate invocable?(contract), to: Tools

  @doc """
  The tools with no code behind them — in a list of names, or in a change request.

  Both readings are the same question asked at different moments: once while
  editing a definition, once while deciding whether it may be published.
  """
  @spec unimplemented_tools([String.t()] | Schema.ChangeRequest.t()) :: [String.t()]
  def unimplemented_tools(names) when is_list(names), do: Tools.unimplemented(names)

  def unimplemented_tools(%Schema.ChangeRequest{} = change_request),
    do: ChangeRequests.unimplemented_tools(change_request)

  @doc "The tools whose code disagrees with their contract, by name or by change request."
  @spec unfulfilled_tools([String.t()] | Schema.ChangeRequest.t()) :: [String.t()]
  def unfulfilled_tools(names) when is_list(names), do: Tools.unfulfilled(names)

  def unfulfilled_tools(%Schema.ChangeRequest{} = change_request),
    do: ChangeRequests.unfulfilled_tools(change_request)

  @doc "Of these tool names, the ones too dangerous to run from the builder."
  defdelegate not_invocable(names), to: Tools

  @doc "The tool contracts, shaped for an MCP server."
  defdelegate mcp_tools(), to: Tools

  @doc "Re-check every contract against the host's code."
  defdelegate reconcile_tools(), to: Tools, as: :reconcile

  @doc "Run a tool test case: call the tool for real and record what came back."
  defdelegate run_tool_case(test_case), to: Tools.Invocation, as: :run

  @doc "Check arguments against a tool contract's input schema."
  defdelegate check_tool_args(contract, args), to: Tools.Invocation, as: :check_schema

  @doc "Whether a contract says anything about what the tool returns."
  defdelegate tool_output_declared?(output), to: Tools.Output, as: :declared?

  @doc "A tool contract's output declaration, from whatever shape it arrived in."
  defdelegate tool_output(attrs), to: Tools.Output, as: :normalise

  @doc "The context variables a tool contract's description interpolates."
  defdelegate tool_variables(contract), to: Schema.ToolContract, as: :variables

  # ── Middleware ─────────────────────────────────────────────────────────────

  @doc "Every middleware contract."
  defdelegate middleware(), to: Middleware, as: :list

  @doc "One middleware contract by name, or `nil`."
  defdelegate middleware_contract(name), to: Middleware, as: :get

  @doc "Every version of a middleware contract."
  defdelegate middleware_versions(name), to: Middleware, as: :versions

  @doc "Create or amend a middleware contract."
  defdelegate upsert_middleware(attrs), to: Middleware, as: :upsert

  @doc "Whether the host has code behind this middleware contract."
  defdelegate middleware_implemented?(name), to: Middleware, as: :implemented?

  @doc "The module implementing a middleware, or `nil`."
  defdelegate middleware_implementation(name), to: Middleware, as: :implementation

  @doc "Of this middleware list, the entries with no code behind them."
  defdelegate unimplemented_middleware(entries), to: Middleware, as: :unimplemented

  @doc "The names in a definition's middleware list."
  defdelegate middleware_names(entries), to: Middleware, as: :names

  @doc """
  Write a contract for every registered middleware that has none.

  The shipped registry knows the framework's middleware and the host's
  additions; this gives each a catalog entry. Idempotent, and it never
  overwrites a contract somebody has edited.
  """
  defdelegate seed_middleware_contracts(), to: Middleware, as: :seed

  # ── Compositions ───────────────────────────────────────────────────────────

  @doc """
  Author a new agent: an agent with no live version and a version 1 draft
  held by `actor`. Pass `from: definition` to start from a copy of another.
  """
  defdelegate create_agent(attrs, actor, opts \\ []), to: Definitions

  @doc "Archive an agent nothing was ever published for."
  defdelegate archive_agent(agent, actor), to: Definitions

  @doc "Whether a string is a key a host could ask for."
  defdelegate valid_agent_key?(key), to: Definitions, as: :valid_key?

  @doc "Change requests for a subject — an agent or a composition — newest first."
  defdelegate change_requests_for(subject, opts \\ []), to: ChangeRequests, as: :list_for

  @doc "Every composition."
  defdelegate compositions(), to: Compositions, as: :list

  @doc "One composition by key, or `nil`."
  defdelegate composition(key), to: Compositions, as: :get

  @doc "Every version of a composition, newest first."
  defdelegate composition_versions(composition), to: Compositions, as: :versions

  @doc "The live version of a composition, or `nil`."
  defdelegate composition_version(key), to: Compositions, as: :active_version

  @doc """
  Author a composition: a row, and a first version from the pattern's own form.

  A chain is authored as a list of steps, a graph as nodes and edges — the
  pattern normalises whichever into the topology the engine runs.
  """
  defdelegate create_composition(key, pattern, authored, opts \\ []),
    to: Compositions,
    as: :create

  @doc "Record a new version of a composition from a topology."
  defdelegate create_composition_version(composition, topology, opts \\ []),
    to: Compositions,
    as: :create_version

  @doc "Make a composition version the live one."
  defdelegate activate_composition_version(composition, version), to: Compositions, as: :activate

  @doc """
  Author a composition in the builder: a row with no live version, and a
  version 1 draft.

  `attrs` carries `key`, `name`, `description`, `pattern` and `authored` — the
  arrangement in that pattern's own form. The first publish gives it a live
  version.
  """
  defdelegate author_composition(attrs, actor), to: Compositions, as: :author

  @doc "A composition's open draft, or nil."
  defdelegate composition_draft(composition), to: Compositions, as: :draft

  @doc "Open a draft from a composition's live version, or return the one already open."
  defdelegate open_composition_draft(composition, actor), to: Compositions, as: :open_draft

  @doc "Replace a composition draft's arrangement, from its pattern's authored form."
  defdelegate save_composition_draft(draft, authored, actor), to: Compositions, as: :save_draft

  @doc "Discard a composition's open draft. The live version is untouched."
  defdelegate discard_composition_draft(composition, actor), to: Compositions, as: :discard_draft

  @doc "A composition version's arrangement, in its pattern's authored form."
  defdelegate composition_authored(version), to: Compositions, as: :authored

  @doc "Every pattern this build can run."
  defdelegate patterns(), to: Patterns, as: :names

  @doc """
  Open a composition run, without running anything yet.

  The manual loop: `ready/1` says what could run, `advance_composition/2` runs
  it. This is how a host drives a composition through its own job queue.
  """
  defdelegate start_composition(version, input, opts \\ []), to: Engine, as: :start

  @doc "The nodes of a composition run that could run right now."
  defdelegate ready_nodes(run), to: Engine, as: :ready

  @doc """
  Run a composition run's ready nodes and return `{:advanced, run}`,
  `{:gated, run, node}`, `{:done, run}`, or `{:failed, run, node, reason}`.

  A fan-out runs concurrently; see `Atelier.Engine`.
  """
  defdelegate advance_composition(run, opts \\ []), to: Engine, as: :advance

  @doc "Record that `actor` approved one gated node. Approval is per node."
  defdelegate approve_node(run, node, actor), to: Engine, as: :approve

  @doc "Run a composition to the end, or to the first gate that is not open."
  defdelegate run_composition(version, input, opts \\ []), to: Engine, as: :run

  @doc "A composition run's node runs, in the order they were recorded."
  defdelegate node_runs(run), to: Engine, as: :node_runs

  @doc "Reopen a failed composition run so the next advance retries its node."
  defdelegate retry_composition(run), to: Engine, as: :retry

  @doc "Carry on a composition run that already exists — after a retry, or after an approval."
  defdelegate drive_composition(run, opts \\ []), to: Engine, as: :drive

  @doc "Composition runs, newest first, across every composition or for one."
  defdelegate composition_runs(opts \\ []), to: Atelier.Runs, as: :composition_runs

  @doc "A composition run's node traces, in the order they started."
  defdelegate composition_run_traces(run_id), to: Atelier.Traces, as: :for_composition_run

  # ── Environments and transfer ──────────────────────────────────────────────

  @doc "Every registered peer environment."
  defdelegate environments(), to: Environments, as: :list

  @doc "One environment by name, or `nil`."
  defdelegate environment(name), to: Environments, as: :get

  @doc "Register a peer environment."
  defdelegate register_environment(attrs), to: Environments, as: :register

  @doc "Update a peer environment."
  defdelegate update_environment(environment, attrs), to: Environments, as: :update

  @doc "Stop talking to a peer environment."
  defdelegate deactivate_environment(environment), to: Environments, as: :deactivate

  @doc "The outbound key for an environment, or `nil`."
  defdelegate environment_api_key(environment), to: Environments, as: :api_key

  @doc "Whether this node answers transfer requests."
  defdelegate serving?(), to: Environments

  @doc "Whether an inbound key is the one this node accepts."
  defdelegate valid_inbound_key?(key), to: Environments

  @doc "This node's inbound transfer key, or `nil`."
  defdelegate inbound_key(), to: Environments

  @doc "Wrap a definition for the wire."
  defdelegate envelope(definition, opts \\ []), to: Transfer

  @doc "Unwrap and validate an envelope from a peer."
  defdelegate open_envelope(envelope), to: Transfer, as: :open

  @doc """
  What is wrong with a definition that arrived from a peer.

  Findings rather than a verdict: an envelope from another environment may name
  tools this one does not have, and that is worth showing a reviewer rather than
  refusing outright.
  """
  defdelegate envelope_findings(definition), to: Transfer.Validate, as: :findings

  @doc "Land a definition from a peer as a draft, with where it came from attached."
  defdelegate land_envelope(definition, provenance, opts \\ []), to: Transfer.Landing, as: :land

  # ── Definitions as data ────────────────────────────────────────────────────

  @doc "Build a definition, validating it."
  defdelegate new_definition(attrs), to: Definition, as: :new

  @doc "Build a definition, raising when it is invalid."
  defdelegate new_definition!(attrs), to: Definition, as: :new!

  @doc "A definition as a plain map, ready for JSON."
  defdelegate definition_to_map(definition), to: Definition, as: :to_map

  @doc "A definition from a plain map."
  defdelegate definition_from_map(map), to: Definition, as: :from_map

  @doc """
  The content hash of a definition.

  Deterministic across machines and releases — approvals binding to content,
  and churn-free bundles, both rest on that.
  """
  defdelegate content_hash(definition), to: Definition

  @doc "The definition format version this package writes."
  defdelegate definition_format_version(), to: Definition, as: :format_version

  @doc "Whether this definition's prompt is finished at runtime rather than stored whole."
  defdelegate prompt_assembled_at_runtime?(definition), to: Definition

  @doc "The context variables the host can supply for an agent, or `:unknown`."
  defdelegate context_variables(agent_key), to: Context, as: :available

  @doc "The variables a definition needs that nothing supplies."
  def unsatisfiable_context(%Definition{} = definition),
    do: Context.unsatisfiable(definition)

  @doc "Variables a definition's middleware config refers to that it does not declare."
  defdelegate undeclared_middleware_variables(definition),
    to: Context,
    as: :undeclared_placeholders

  def unsatisfiable_context(%Schema.ChangeRequest{} = change_request),
    do: ChangeRequests.unsatisfiable_context(change_request)

  @doc "A definition's system prompt."
  @spec definition_prompt(Definition.t()) :: String.t()
  def definition_prompt(%Definition{system_prompt: prompt}), do: prompt

  @doc "A definition with a different system prompt."
  @spec put_prompt(Definition.t(), String.t()) :: Definition.t()
  def put_prompt(%Definition{} = definition, prompt) when is_binary(prompt),
    do: %{definition | system_prompt: prompt}

  @doc "A definition's model spec."
  @spec definition_model(Definition.t()) :: map()
  def definition_model(%Definition{model: model}), do: model

  @doc "A definition with a different model spec."
  @spec put_model(Definition.t(), map()) :: Definition.t()
  def put_model(%Definition{} = definition, model) when is_map(model),
    do: %{definition | model: model}

  @doc "A definition's tool names."
  @spec definition_tools(Definition.t()) :: [String.t()]
  def definition_tools(%Definition{tools: tools}), do: tools

  @doc "A definition with a different tool list."
  @spec put_tools(Definition.t(), [String.t()]) :: Definition.t()
  def put_tools(%Definition{} = definition, tools) when is_list(tools),
    do: %{definition | tools: tools}

  @doc "A definition's middleware list."
  @spec definition_middleware(Definition.t()) :: [map()]
  def definition_middleware(%Definition{middleware: middleware}), do: middleware

  @doc "A definition with a different middleware list."
  @spec put_middleware(Definition.t(), [map()]) :: Definition.t()
  def put_middleware(%Definition{} = definition, middleware) when is_list(middleware),
    do: %{definition | middleware: middleware}

  @doc "What changed between two definitions, field by field."
  defdelegate definition_diff(base, candidate), to: Definition.Diff, as: :compare

  @doc "Whether two definitions differ in anything that matters."
  defdelegate definition_changed?(base, candidate), to: Definition.Diff, as: :changed?

  @doc "A definition's context variables, from whatever shape they arrived in."
  defdelegate context_variable_list(list), to: Definition.ContextVariable, as: :normalise_all

  @doc """
  A resolved configuration value: `:repo`, `:pubsub`, `:runtime`, `:providers`,
  `:tool_registry`, `:middleware_registry`, `:context_registry`, `:budget_cap`,
  and any of the tunable settings.

  Raises for a required key that is not configured, because a missing repo is a
  boot problem and finding out at boot is the point.
  """
  @spec config(atom()) :: term()
  def config(:repo), do: Config.repo!()
  def config(:pubsub), do: Config.pubsub!()
  def config(:runtime), do: Config.runtime!()
  def config(:tool_registry), do: Config.tool_registry()
  def config(:middleware_registry), do: Config.middleware_registry()
  def config(:context_registry), do: Config.context_registry()
  def config(:providers), do: Atelier.Providers.all()
  def config(:budget_cap), do: Config.budget_cap()
  def config(key) when is_atom(key), do: Config.setting(key)

  @doc "The correlation fields this host declared: what a run can be filtered by."
  defdelegate correlation_fields(), to: Correlation, as: :fields

  @doc "The names of the correlation fields."
  defdelegate correlation_names(), to: Correlation, as: :names

  @doc "The correlation fields that get an index."
  defdelegate indexed_correlation_fields(), to: Correlation, as: :indexed

  @doc "One correlation field by name, or `nil`."
  defdelegate correlation_field(name), to: Correlation, as: :fetch

  # ── Actors ─────────────────────────────────────────────────────────────────

  @doc """
  An actor: who is doing this, and what they are allowed to do.

      Atelier.actor("someone@example.com", permissions: [:view, :draft])
  """
  defdelegate actor(id, opts \\ []), to: Actor, as: :new

  @doc "The actor for a request nobody signed."
  defdelegate anonymous_actor(), to: Actor, as: :anonymous

  @doc "Whether an actor holds a permission."
  defdelegate can?(actor, permission), to: Actor

  @doc "Whether an actor is a known person rather than an anonymous request."
  defdelegate identified?(actor), to: Actor

  @doc "Every permission this library recognises."
  defdelegate permissions(), to: Actor

  @doc "Remember an actor's display label, so history reads as names."
  defdelegate remember_actor(actor), to: Actors, as: :remember

  @doc "The display label for an actor id, or `nil`."
  defdelegate actor_label(id), to: Actors, as: :label

  @doc "Display labels for many actor ids."
  defdelegate actor_labels(ids), to: Actors, as: :labels

  # ── Maintenance ────────────────────────────────────────────────────────────

  @doc """
  Everything this database holds, as one bundle.

  Options name what to include — `:agents`, `:compositions`, `:tools`,
  `:middleware`, `:cases` — and default to all of them. A partial bundle is a
  first-class thing: one agent travels on its own.
  """
  @spec export_bundle(keyword()) :: String.t()
  def export_bundle(opts \\ []), do: Atelier.Bundle.Snapshot.take(opts)

  @doc "A bundle built from definitions in memory, with no database involved."
  @spec bundle([Definition.t()] | keyword(), keyword()) :: String.t()
  def bundle(definitions_or_parts, opts \\ [])

  def bundle([%Definition{} | _] = definitions, opts),
    do: Atelier.Bundle.encode([agents: definitions], opts)

  def bundle([], opts), do: Atelier.Bundle.encode([], opts)
  def bundle(parts, opts), do: Atelier.Bundle.encode(parts, opts)

  @doc """
  Import a bundle into this database.

  Options: `:on_conflict` — `:skip` (default) leaves an agent the database
  already has alone; `:draft` lands the incoming definition as a draft for
  somebody to review. Never publishes over a live version either way.
  """
  @spec import_bundle(String.t() | map(), keyword()) :: {:ok, map()} | {:error, term()}
  def import_bundle(bundle, opts \\ []),
    do: Atelier.Bundle.Writer.write(Atelier.Config.repo!(), bundle, opts)

  @doc "Read an exported JSON document back."
  defdelegate decode_export(json), to: Export, as: :decode

  @doc "Whether two exported documents differ in anything that matters."
  defdelegate export_changed?(left, right), to: Export, as: :changed?
end

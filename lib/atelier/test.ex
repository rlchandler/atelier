defmodule Atelier.Test do
  @moduledoc """
  Helpers for testing an application that uses `Atelier`.

  Everything here would be a smell in application code and is ordinary in a
  test: opening a draft without a person, publishing without a review, running
  an agent without paying a provider. Keeping them in their own module is what
  lets `Atelier` stay small enough to read.

  This module ships in the package and is loaded in every environment — the same
  arrangement as `Phoenix.ConnTest` and `Ecto.Adapters.SQL.Sandbox`, and for the
  same reason: Mix compiles a dependency under its own `MIX_ENV`, so a library
  cannot know it is being built for somebody's test run. What keeps
  `force_publish/2` out of application code is the boundary test in
  `atelier/test/atelier/boundary_test.exs`, which fails the build
  with a file and a line — a stronger guarantee than absence, because absence
  only produces an unknown-module error at the point somebody was already
  determined to call it.

      use ExUnit.Case
      import Atelier.Test

      setup do
        install_stub_runtime()
        :ok
      end

      test "a terser prompt still names the tool" do
        {_agent, cr} = propose("conversation", author(), &put_prompt(&1, "Be terse."))
        {:ok, _} = approve_and_publish(cr, reviewer())

        assert Atelier.definition("conversation").system_prompt == "Be terse."
      end

  ## Runs that cost nothing

  `install_stub_runtime/1` swaps the configured runtime for one that records the
  request and answers with a canned turn. The recorded request is the assertion
  surface — it is how a test proves the builder passed tools as schemas and that
  no callable function ever reached the provider layer. Requests arrive in the
  calling process's mailbox as `{:replay_request, request}`, which
  `assert_request/0` reads.

  A test that cares what `:stubbed` and `:integration` actually do wants the
  real runtime and a cassette, not this.
  """

  import ExUnit.Assertions

  alias Atelier.Actor
  alias Atelier.ChangeRequests
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Drafts
  alias Atelier.Fixtures
  alias Atelier.Middleware
  alias Atelier.Publish
  alias Atelier.Resolver
  alias Atelier.Tools

  @doc """
  Install a runtime that records requests instead of spending money.

  Restored on exit. `opts` are handed to the stub: `:content` sets the canned
  reply, `:result` can be `{:error, reason}` to make runs fail.
  """
  @spec install_stub_runtime(keyword()) :: :ok
  def install_stub_runtime(opts \\ []) do
    swap_runtime(__MODULE__.StubRuntime)
    Application.put_env(:atelier, :__stub_runtime_owner__, self())
    Application.put_env(:atelier, :__stub_runtime_opts__, opts)

    ExUnit.Callbacks.on_exit(fn ->
      Application.delete_env(:atelier, :__stub_runtime_owner__)
      Application.delete_env(:atelier, :__stub_runtime_opts__)
    end)

    :ok
  end

  @doc """
  Insert a trace row directly, for a test that needs one to exist.

  Bypasses the Collector and its batching: `id`, `agent_id`, `kind`, and
  `status` default sensibly, and any declared correlation field can be set.
  """
  @spec insert_trace(map()) :: Atelier.Schema.Trace.t()
  def insert_trace(attrs \\ %{}) do
    {:ok, trace} =
      Atelier.Traces.insert_trace(
        Map.merge(
          %{
            id: Ecto.UUID.generate(),
            agent_id: "test-agent",
            kind: "test",
            status: "completed",
            started_at: DateTime.utc_now(),
            ended_at: DateTime.utc_now()
          },
          Map.new(attrs)
        )
      )

    trace
  end

  @doc "Append one raw event to a trace."
  @spec insert_trace_event(String.t(), integer(), String.t(), map()) ::
          Atelier.Schema.TraceEvent.t()
  def insert_trace_event(trace_id, seq, type, payload) do
    {:ok, event} =
      Atelier.Traces.insert_event(%{trace_id: trace_id, seq: seq, type: type, payload: payload})

    event
  end

  @doc """
  A trace with one `llm_interaction`, shaped like the real thing: returns
  `{trace, event}`. `attrs` may carry `:trace` overrides and a `:payload`.
  """
  @spec captured_interaction(map()) :: {Atelier.Schema.Trace.t(), Atelier.Schema.TraceEvent.t()}
  def captured_interaction(attrs \\ %{}) do
    trace = insert_trace(Map.merge(%{kind: "onboarding:app_name"}, Map.get(attrs, :trace, %{})))

    event =
      insert_trace_event(
        trace.id,
        1,
        "llm_interaction",
        Map.get(attrs, :payload, interaction_payload())
      )

    {trace, event}
  end

  @doc "A minimal captured `llm_interaction` payload, shaped like the real thing."
  @spec interaction_payload(map()) :: map()
  def interaction_payload(overrides \\ %{}) do
    Map.merge(
      %{
        "request" => %{
          "provider" => "grok",
          "model" => "grok-4.3",
          "params" => %{"temperature" => 0.2},
          "system" => "You are a helpful assistant.",
          "messages" => [%{"role" => "user", "content" => "hello"}],
          "tools" => []
        },
        "response" => %{
          "content" => "hi there",
          "message" => %{"role" => "assistant", "content" => "hi there"},
          "tool_calls" => []
        }
      },
      overrides
    )
  end

  @doc """
  Call one of the tools a stubbed run was handed, by name, the way the model
  would. For scripting an assistant turn: the stub's three-argument
  `content:` function receives the run's options, and this finds the tool in
  them and runs it.

      install_stub_runtime(content: fn _definition, _input, opts ->
        Atelier.Test.call_tool(opts, "put_prompt", %{"prompt" => "Be terse."})
        "Done — I put a terser prompt on the draft."
      end)
  """
  @spec call_tool(keyword(), String.t(), map()) :: term()
  def call_tool(opts, name, args) do
    case Enum.find(Keyword.get(opts, :tools, []), &(&1.name == name)) do
      nil ->
        {:error,
         "no tool named #{name}; the run was handed: " <>
           Enum.map_join(Keyword.get(opts, :tools, []), ", ", & &1.name)}

      tool ->
        # What the model would see: the tool's text, not the function's tuple.
        # A tool reaches a run either as an `Atelier.Tools.Spec`, which names
        # no framework, or already converted into the adapter's own function
        # type — so call whichever this is.
        case invoke_tool(tool, args, Keyword.get(opts, :tool_context, %{})) do
          {:ok, text} -> text
          {:error, text} -> "error: #{inspect(text)}"
          other -> other
        end
    end
  end

  defp invoke_tool(%Atelier.Tools.Spec{run: run}, args, context), do: run.(args, context)
  defp invoke_tool(%{function: fun}, args, context), do: fun.(args, context)

  @doc """
  The messages and tool definitions a captured request rebuilds into, exactly
  as a replay would send them, in the configured runtime's own shapes. The
  tools carry stub functions that are never reached.

  `{[], []}` when the configured adapter cannot rebuild one — a trace is
  neutral JSON, and turning it back into something runnable is the adapter's
  knowledge rather than this library's.
  """
  @spec rebuild_request(map()) :: {[struct()], [struct()]}
  def rebuild_request(request),
    do: Atelier.Runtime.optional(:rebuild_request, [request], {[], []})

  @doc "Write every buffered trace event now."
  @spec flush_traces() :: :ok
  def flush_traces, do: Atelier.Traces.Collector.flush()

  @doc """
  Install a runtime that serves `:replay` and refuses everything else.

  For proving the builder *refuses* a mode rather than attempting one — the case
  a host on a framework this library has no adapter for would hit.
  """
  @spec install_replay_only_runtime() :: :ok
  def install_replay_only_runtime, do: swap_runtime(__MODULE__.ReplayOnlyRuntime)

  defp swap_runtime(module) do
    previous = Application.get_env(:atelier, :runtime)
    Application.put_env(:atelier, :runtime, module)

    # The stub stands in for a runtime; it does not stand in for a *framework*.
    # Building an agent and listing a framework's middleware are delegated to
    # whatever was configured before the swap, so a test that installs the stub
    # still builds real agents and still publishes definitions that name real
    # middleware. With nothing configured — a host that runs no framework — the
    # stub answers those two honestly instead of naming an adapter this package
    # does not depend on.
    Application.put_env(:atelier, :__stub_runtime_base__, previous)
    Application.put_env(:atelier, :runtime, module)

    ExUnit.Callbacks.on_exit(fn ->
      Application.delete_env(:atelier, :__stub_runtime_base__)

      if previous do
        Application.put_env(:atelier, :runtime, previous)
      else
        Application.delete_env(:atelier, :runtime)
      end
    end)

    :ok
  end

  @doc """
  The next request the stub runtime recorded.

  Fails the test when none arrives, which is usually the more interesting
  failure: it means the run never reached the runtime at all.
  """
  @spec assert_request(timeout()) :: map()
  def assert_request(timeout \\ 1_000) do
    receive do
      {:replay_request, request} -> request
    after
      timeout -> flunk("no run reached the runtime within #{timeout}ms")
    end
  end

  @doc """
  Write a contract for every tool the host's registry declares.

  The contracts are what the builder edits against; without them a definition
  naming a tool has nothing to check itself against, and every publish is
  blocked on a contract nobody wrote.
  """
  @spec seed_tools() :: :ok
  def seed_tools do
    Tools.reconcile()
    :ok
  end

  @doc """
  Write a bare contract for every middleware the host's registry implements.

  Bare on purpose: `Atelier.Middleware.Registry` reports *which* middleware
  exist, not what each one's options are, so this can only write names. A host
  whose registry knows more — descriptions, options, which are locked — should
  seed from that instead; this exists so a test that only needs the names to
  resolve does not have to.
  """
  @spec seed_middleware() :: :ok
  def seed_middleware do
    registry = Atelier.config(:middleware_registry)

    if Atelier.Config.exports?(registry, :implementations, 0) do
      for name <- registry.implementations() do
        Middleware.upsert(%{name: name, changelog: "Seeded for a test"})
      end
    end

    :ok
  end

  # ── Actors ─────────────────────────────────────────────────────────────────

  @doc "An actor who may draft and propose, but not approve their own work."
  @spec author(String.t()) :: Actor.t()
  def author(id \\ "test-author"),
    do: Actor.new(id, name: "Author", permissions: [:view, :draft, :approve, :publish])

  @doc "A second actor, so approval has somebody to come from."
  @spec reviewer(String.t()) :: Actor.t()
  def reviewer(id \\ "test-reviewer"),
    do: Actor.new(id, name: "Reviewer", permissions: [:view, :draft, :approve, :publish])

  @doc "An actor who may only look."
  @spec viewer(String.t()) :: Actor.t()
  def viewer(id \\ "test-viewer"), do: Actor.new(id, permissions: [:view])

  # ── Drafts, change requests, publishing ────────────────────────────────────

  @doc """
  Open a draft on an agent, seeded from what is published.

  Returns `{agent, draft_version}` with the agent reloaded, because the draft id
  is on the agent row and a stale copy is the commonest cause of a confusing
  failure here.
  """
  @spec draft(String.t(), Actor.t()) :: {struct(), struct()}
  def draft(agent_key, actor \\ nil) do
    actor = actor || author()
    agent = agent!(agent_key)
    {:ok, version} = Drafts.open(agent, actor)
    {agent!(agent_key), version}
  end

  @doc """
  Open a draft and write a changed definition into it.

  `change` is either a function from the published definition to a new one, or a
  map of fields to merge:

      draft_with("conversation", author(), &Atelier.put_prompt(&1, "Be terse."))
      draft_with("conversation", author(), %{system_prompt: "Be terse."})
  """
  @spec draft_with(String.t(), Actor.t(), (Definition.t() -> Definition.t()) | map()) :: struct()
  def draft_with(agent_key, actor, change) do
    {_agent, version} = draft(agent_key, actor)
    {:ok, live} = Drafts.definition(agent!(agent_key))
    {:ok, _} = Drafts.update(version, apply_change(live, change), actor)
    agent!(agent_key)
  end

  defp apply_change(definition, change) when is_function(change, 1), do: change.(definition)
  defp apply_change(definition, %{} = change), do: struct!(definition, change)

  @doc """
  Draft a change and open a change request for it in one step.

  Returns `{agent, change_request}`.
  """
  @spec propose(String.t(), Actor.t(), (Definition.t() -> Definition.t()) | map(), map()) ::
          {struct(), struct()}
  def propose(agent_key, actor, change, attrs \\ %{title: "a change"}) do
    agent = draft_with(agent_key, actor, change)
    {:ok, change_request} = ChangeRequests.open(agent, actor, attrs)
    {agent!(agent_key), change_request}
  end

  @doc """
  Approve a change request as somebody else, and publish it.

  The author cannot approve their own change, so `reviewer` must differ from
  whoever opened it — passing the same actor is a test bug this will surface as
  `{:error, :author_cannot_approve}`.
  """
  @spec approve_and_publish(struct(), Actor.t()) :: {:ok, struct()} | {:error, term()}
  def approve_and_publish(change_request, reviewer \\ nil) do
    reviewer = reviewer || reviewer()

    with {:ok, approved} <- ChangeRequests.approve(change_request, reviewer),
         {:ok, published} <- Publish.publish(approved, reviewer) do
      Resolver.invalidate(published.agent_id || approved.agent_id)
      {:ok, published}
    end
  end

  @doc """
  Make a definition live with no draft, no review, and no approval.

  For arranging the *state* a test is about rather than testing the path that
  produces it. When the review path is the subject, use `propose/4` and
  `approve_and_publish/2` — this one deliberately skips every check they exist
  to make.
  """
  @spec force_publish(String.t(), Definition.t()) :: Definition.t()
  def force_publish(agent_key, %Definition{} = definition) do
    agent = agent!(agent_key)
    {:ok, version} = Definitions.create_version(agent, definition, actor_id: "test")

    Atelier.Activations.activate(agent.key, version.id, actor_id: "test")
    Resolver.invalidate(agent.key)
    definition
  end

  @doc """
  Assert that a change request cannot be published, and why.

  Passing `reasons` asserts the exact blockers; passing none asserts only that
  there is at least one, which is the weaker claim and usually the wrong one.
  """
  @spec refute_publishable(struct(), [atom() | {atom(), term()}] | nil) :: [term()]
  def refute_publishable(change_request, reasons \\ nil) do
    blockers = ChangeRequests.blockers(change_request, reviewer())

    if blockers == [] do
      flunk("expected #{inspect(change_request.id)} to be blocked, but it is publishable")
    end

    if reasons do
      kinds =
        Enum.map(blockers, fn
          {kind, _detail} -> kind
          kind -> kind
        end)

      for reason <- reasons do
        assert reason in kinds or reason in blockers,
               "expected #{inspect(reason)} among blockers, got #{inspect(blockers)}"
      end
    end

    blockers
  end

  @doc """
  Record a version without publishing it.

  `:status` is `"draft"` or `"published"` — a published version that is not
  *live* is a real state, and it is the one a peer asks for by number.
  """
  @spec version(struct(), Definition.t(), keyword()) :: struct()
  def version(agent, %Definition{} = definition, opts \\ []) do
    {:ok, version} = Definitions.create_version(agent, definition, opts)
    version
  end

  @doc """
  Point an agent at a version, with no review and no activation record.

  For arranging state directly — a test about what happens *after* a version
  went live has no reason to walk through the review that put it there.
  """
  @spec make_live(struct(), struct()) :: struct()
  def make_live(agent, version) do
    agent =
      agent
      |> Atelier.Schema.Agent.changeset(%{active_version_id: version.id})
      |> Atelier.Config.repo!().update!()

    Resolver.invalidate(agent.key)
    agent
  end

  @doc """
  Deliver a cache invalidation the way another node's publish would.

  Sends the broadcast and waits for it to be handled, so the assertion after it
  is not racing the subscriber.
  """
  @spec deliver_invalidation(String.t()) :: :ok
  def deliver_invalidation(agent_key) do
    send(invalidator(), {:atelier_invalidate, agent_key})
    :sys.get_state(invalidator())
    :ok
  end

  @doc "The cache-invalidation process, for tests that assert on it directly."
  @spec invalidator() :: atom()
  def invalidator, do: Atelier.CacheInvalidator

  # ── Fixtures and cases ─────────────────────────────────────────────────────

  @doc """
  A fixture for an agent, with sensible defaults.

      fixture("conversation", name: "asks for help", input: %{"message" => "help"})

  The first argument is the agent's **key**, and it is resolved to an id — which
  it was not, for as long as this helper had no caller: it wrote the key into
  `agent_id`, so every fixture it made belonged to no agent, and every case built
  on one reported `not_evaluated` forever.
  """
  @spec fixture(String.t(), keyword()) :: struct()
  def fixture(agent_key, opts \\ []) do
    attrs =
      %{
        agent_id: agent_id!(agent_key),
        name: Keyword.get(opts, :name, "test fixture"),
        input: Keyword.get(opts, :input, %{}),
        context: Keyword.get(opts, :context, %{})
      }
      |> Map.merge(Map.new(Keyword.drop(opts, [:name, :input, :context])))

    {:ok, fixture} = Fixtures.create(attrs, author())
    fixture
  end

  @doc "A fixture built from something that really happened."
  @spec fixture_from(map(), keyword()) :: struct()
  def fixture_from(interaction, opts \\ []) do
    {:ok, fixture} = Fixtures.from_interaction(interaction, author(), opts)
    fixture
  end

  # A key, an id, or an agent. The helpers take keys because that is what a
  # suite has written down; the columns take ids.
  defp agent_id!(%{id: id}), do: id

  defp agent_id!(key) when is_binary(key) do
    case Atelier.Definitions.get_agent_by_key(key) do
      nil -> key
      agent -> agent.id
    end
  end

  @doc "Run one test case against a definition and return its result."
  @spec run_case(struct(), Definition.t()) :: map()
  def run_case(test_case, definition) do
    {:ok, test_run} =
      Atelier.run_suite(test_case.agent_id, definition, case_ids: [test_case.id])

    test_run
  end

  @doc "Run an agent's whole suite against a definition."
  @spec run_suite(String.t(), Definition.t(), keyword()) :: map()
  def run_suite(agent_key, definition, opts \\ []) do
    {:ok, test_run} = Atelier.run_suite(agent_key, definition, opts)
    test_run
  end

  @doc """
  A run that never ran, for exercising assertions against a known execution.

  Takes the fields you care about — `:interactions`, `:response`, `:status` —
  and fills in the rest. Nothing is written; this is a struct, not a row.
  """
  @spec run_stub(keyword()) :: struct()
  def run_stub(opts \\ []) do
    interactions = Keyword.get(opts, :interactions)

    execution =
      if interactions do
        %{"interactions" => interactions, "mode" => Keyword.get(opts, :mode, "stubbed")}
      end

    %Atelier.Schema.Run{
      status: Keyword.get(opts, :status, "completed"),
      response: Keyword.get(opts, :response, %{}),
      execution: execution
    }
  end

  # ── Assertions ─────────────────────────────────────────────────────────────

  @doc "Assert that a run called a tool."
  @spec assert_calls_tool(struct(), String.t()) :: struct()
  def assert_calls_tool(run, name) do
    called = tool_calls(run)

    assert name in called,
           "expected the run to call #{inspect(name)}, called: #{inspect(called)}"

    run
  end

  @doc "Assert that a run did not call a tool."
  @spec refute_calls_tool(struct(), String.t()) :: struct()
  def refute_calls_tool(run, name) do
    called = tool_calls(run)

    refute name in called,
           "expected the run not to call #{inspect(name)}, called: #{inspect(called)}"

    run
  end

  @doc """
  Assert that a run finished within a number of turns.

  A turn is a model call. This is the assertion that catches a prompt change
  turning a one-shot answer into a five-round conversation with itself.
  """
  @spec assert_turns_at_most(struct(), pos_integer()) :: struct()
  def assert_turns_at_most(run, limit) do
    turns = length(run.interactions || [])

    assert turns <= limit, "expected at most #{limit} turns, the run took #{turns}"

    run
  end

  defp tool_calls(run) do
    (run.interactions || [])
    |> Enum.flat_map(&Map.get(&1, "tool_calls", []))
    |> Enum.map(&Map.get(&1, "name"))
    |> Enum.reject(&is_nil/1)
  end

  defp agent!(key), do: Definitions.get_agent_by_key(key) || raise("no agent #{inspect(key)}")
end

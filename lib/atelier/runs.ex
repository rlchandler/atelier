defmodule Atelier.Runs do
  @moduledoc """
  Executing a definition against a test input, and keeping every result.

  Append-only. Re-running an unchanged definition appends a **sibling sample**
  rather than replacing the previous result, because one sample of a stochastic
  system is an anecdote; editing a completed run forks a **child**, so a rejected
  branch stays visible next to the one that won.

  What a run *does* depends on its mode (`Atelier.Runtime`). `:replay` is
  one request to a chat model and executes nothing — the default, and what every
  run did before modes existed. `:stubbed` runs the real agent with its
  middleware and answers each tool call from the case's stubs. `:integration`
  executes the tools for real, and is gated well before it reaches here.

  A run is about a subject (`Atelier.Subject`) and records its target — the
  draft, version, or unsaved working copy it ran against — so a reader can tell
  "the draft as of Tuesday" from "v7" without comparing hashes.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Request
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Subject
  alias Atelier.Tools

  @doc """
  Runs for a subject, newest first.

  Options: `:limit`; `:before_seq` to page further back; `:fixture_id` to see
  one input's history; `:target` — `{kind, ref}` — to see only the runs against
  one draft or one version. A composition's node runs are omitted unless
  `:nodes` is true — they belong to their composition run and are read through
  it.
  """
  @spec list(Subject.t() | String.t(), keyword()) :: [Run.t()]
  def list(subject_or_id, opts \\ []) do
    subject = Subject.from(subject_or_id)

    query = from(r in Run, where: ^Subject.where(subject), order_by: [desc: r.seq])

    query =
      if Keyword.get(opts, :nodes, false),
        do: query,
        else: from(r in query, where: is_nil(r.iteration))

    query =
      Enum.reduce(opts, query, fn
        {:limit, limit}, q ->
          from(r in q, limit: ^limit)

        {:before_seq, seq}, q ->
          from(r in q, where: r.seq < ^seq)

        {:fixture_id, id}, q ->
          from(r in q, where: r.fixture_id == ^id)

        {:target, {kind, ref}}, q ->
          from(r in q,
            where: r.target_kind == ^to_string(kind) and r.target_ref == ^to_string(ref)
          )

        _other, q ->
          q
      end)

    repo().all(query)
  end

  @doc """
  Composition runs, newest first, across every composition or for one (`:composition_id`).

  Options: `:composition_id`, `:status`, `:mode`, `:limit` (default 100), and
  `:order` — `{field, :asc | :desc}` over `:started`, `:duration` or
  `:status`.

  Ordered in the query rather than after it, because the limit is applied
  first: sorting a page of the newest hundred by duration answers a different
  question from "the slowest runs there are".
  """
  @spec composition_runs(keyword()) :: [Run.t()]
  def composition_runs(opts \\ []) do
    from(r in Run,
      where: r.subject == "composition" and is_nil(r.iteration),
      limit: ^Keyword.get(opts, :limit, 100)
    )
    |> composition_run_filter(:composition_id, Keyword.get(opts, :composition_id))
    |> composition_run_filter(:status, Keyword.get(opts, :status))
    |> composition_run_filter(:mode, Keyword.get(opts, :mode))
    |> composition_run_order(Keyword.get(opts, :order, {:started, :desc}))
    |> repo().all()
  end

  defp composition_run_filter(query, _field, value) when value in [nil, ""], do: query

  defp composition_run_filter(query, field, value),
    do: from(r in query, where: field(r, ^field) == ^value)

  # A run still going has no duration, and a nulls-first sort would put every
  # one of them ahead of the slowest finished run.
  defp composition_run_order(query, {:duration, :asc}),
    do: from(r in query, order_by: [asc_nulls_last: r.latency_ms])

  defp composition_run_order(query, {:duration, :desc}),
    do: from(r in query, order_by: [desc_nulls_last: r.latency_ms])

  defp composition_run_order(query, {:status, direction}),
    do: from(r in query, order_by: [{^direction, r.status}, desc: r.inserted_at])

  defp composition_run_order(query, {_started, direction}),
    do: from(r in query, order_by: [{^direction, r.inserted_at}])

  @doc "The fields `composition_runs/1` can be ordered by."
  @spec composition_run_orders() :: [atom()]
  def composition_run_orders, do: [:started, :duration, :status]

  @doc "One run by id, or nil."
  @spec get(String.t()) :: Run.t() | nil
  def get(id), do: repo().get(Run, id)

  @doc """
  Run `definition` against `fixture` for a subject, and record the result.

  The first argument is an `Atelier.Subject`, or an agent id as every call site
  passed before subjects existed.

  Options:

    * `:model` — override the definition's model spec, which is how one fixture
      is run across several models at once
    * `:label` — a name for this run
    * `:parent_run_id` — records that this run forked from another
    * `:version_id` — the version this definition came from, when it has one
    * `:target` — `{:draft, id}`, `{:version, number}`, or `{:working, hash}`:
      what this run was against, as a reader would name it
    * `:mode` — `:replay` (default), `:stubbed`, or `:integration`
    * `:tool_stubs` — what each tool returns, for `:stubbed`
    * `:middleware` — per-run overrides of the definition's stack
    * `:iteration` — for a node run, which attempt at that node this was
    * `:trusted` — a host's own production run, which no refusal applies to

  A failure to build the request is recorded as an errored run rather than
  returned as a bare error: an attempt that failed because a required context
  variable was missing is a result worth keeping, and dropping it means the same
  mistake gets made again with nothing to show for the first time.
  """
  @spec run(Subject.t() | String.t(), Definition.t(), Fixture.t() | map(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def run(subject_or_id, %Definition{} = definition, fixture_or_input, opts \\ []) do
    subject = Subject.from(subject_or_id)
    {fixture_id, input} = resolve_input(fixture_or_input)

    # The id is decided here rather than by the insert, so the trace the
    # runtime captures can name the run that produced it.
    #
    # `:into` and not `:run_id`. `run_id` is a *correlation* field in more than
    # one host's `config :atelier, correlation:`, so a host's `build_opts/2`
    # passes it as "which of my runs is this about" — and the engine merges those
    # opts over its own. The two meanings collided silently: every node of a
    # composition wrote into one row keyed by the host's run, so the claim rows
    # stayed empty and the second node overwrote the first. Nothing failed; the
    # record was simply wrong.
    run_id = Keyword.get(opts, :into) || Ecto.UUID.generate()
    opts = Keyword.put(opts, :node_run_id, run_id)

    base =
      subject
      |> Subject.columns()
      |> Map.merge(target_attrs(opts))
      |> Map.merge(%{
        id: run_id,
        version_id: Keyword.get(opts, :version_id),
        definition_hash: Definition.content_hash(definition),
        fixture_id: fixture_id,
        seq: next_seq(subject),
        label: Keyword.get(opts, :label) || label_for(subject, definition, fixture_id),
        parent_run_id: Keyword.get(opts, :parent_run_id),
        iteration: Keyword.get(opts, :iteration),
        mode: to_string(Keyword.get(opts, :mode, :replay))
      })

    case Request.build(definition, input, opts) do
      {:ok, request} ->
        execute(base, definition, input, request, opts)

      {:error, reason} ->
        insert(Map.merge(base, %{request: %{}, status: "error", error: describe(reason)}))
    end
  end

  @doc """
  Record what production did as a run.

  `payload` is a captured `llm_interaction`: its `request` and `response`,
  and `token_usage` and `latency_ms` when the capture had them. The run is
  completed, labelled `baseline`, against `fixture`, with target `captured`
  and the trace as its ref, under the definition hash of the request's own
  prompt and model (`captured_definition/2`). Nothing is sent anywhere; this
  is the answer production already gave, kept so the next run has something
  to be read against.

  Options: `:trace_id`, `:label`.
  """
  @spec record_captured(Atelier.Schema.Agent.t(), Fixture.t(), map(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def record_captured(%Atelier.Schema.Agent{} = agent, %Fixture{} = fixture, payload, opts \\ []) do
    request = payload["request"] || %{}
    response = payload["response"] || %{}
    content = response["content"] || ""

    with {:ok, definition} <- captured_definition(agent.key, request) do
      subject = Subject.agent(agent)

      insert(
        subject
        |> Subject.columns()
        |> Map.merge(%{
          seq: next_seq(subject),
          label: Keyword.get(opts, :label, "baseline"),
          fixture_id: fixture.id,
          definition_hash: Definition.content_hash(definition),
          target_kind: "captured",
          target_ref: Keyword.get(opts, :trace_id),
          mode: "replay",
          status: "completed",
          request: request,
          response: %{"content" => content},
          execution: %{
            "mode" => "replay",
            "interactions" => [
              %{
                "request" => request,
                "response" => %{"content" => content},
                "tool_calls" => response["tool_calls"] || [],
                "tool_results" => [],
                "token_usage" => payload["token_usage"] || %{},
                "latency_ms" => payload["latency_ms"]
              }
            ],
            "middleware" => [],
            "stubbed_tools" => []
          },
          token_usage: payload["token_usage"] || %{},
          latency_ms: payload["latency_ms"]
        })
      )
    end
  end

  @doc """
  The working copy a captured request implies: its prompt as sent — rendered,
  so no context variables — and its provider, model, and parameters, over
  `agent_key`. Re-running it unchanged hashes the same as the baseline, so the
  re-run reads as a sample rather than a change.
  """
  @spec captured_definition(String.t(), map()) :: {:ok, Definition.t()} | {:error, term()}
  def captured_definition(agent_key, request) when is_map(request) do
    params = request["params"] || %{}

    Definition.new(%{
      agent_key: agent_key,
      system_prompt: request["system"] || "",
      model:
        %{
          "provider" => request["provider"],
          "model" => request["model"],
          "temperature" => params["temperature"],
          "max_tokens" => params["max_tokens"]
        }
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()
    })
  end

  @doc """
  Run one definition against several fixtures, or one fixture across several
  models — the two shapes of a batch.

  Sequential on purpose. These are real provider calls that cost real money, and
  a parallel batch that half-fails leaves a bill and an unclear picture.
  """
  @spec batch(Subject.t() | String.t(), Definition.t(), [Fixture.t() | map()], keyword()) ::
          [Run.t()]
  def batch(subject_or_id, %Definition{} = definition, inputs, opts \\ []) do
    Enum.map(inputs, fn input ->
      case run(subject_or_id, definition, input, opts) do
        {:ok, run} -> run
        {:error, _} -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Re-run from `run`, recording that this attempt came from it.

  This is what "editing a completed run" means: the parent is preserved exactly
  as it was, and the new attempt hangs off it. History becomes a tree, and the
  branches that were tried and rejected stay visible — which is usually the part
  that stops the same idea being tried twice.
  """
  @spec fork(Run.t(), Definition.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def fork(%Run{} = run, %Definition{} = definition, opts \\ []) do
    input =
      case run.fixture_id && repo().get(Fixture, run.fixture_id) do
        %Fixture{} = fixture -> fixture
        _ -> %{"messages" => run.request["messages"] || [], "tools" => run.request["tools"] || []}
      end

    run(Subject.of(run), definition, input, Keyword.put(opts, :parent_run_id, run.id))
  end

  @doc "The runs that forked from `run`, oldest first."
  @spec children(Run.t()) :: [Run.t()]
  def children(%Run{id: id}) do
    repo().all(from(r in Run, where: r.parent_run_id == ^id, order_by: [asc: r.seq]))
  end

  @doc """
  Compare two runs: what differed in the request, and what differed in the answer.

  The request half is structural and the response half is line-based, because a
  request has a known shape and a response is prose. Both are needed: "the answer
  changed" is only useful next to "and here is what I changed to cause it".
  """
  @spec compare(Run.t(), Run.t()) :: map()
  def compare(%Run{} = base, %Run{} = candidate) do
    response_ops =
      Atelier.TextDiff.lines(Run.response_text(base), Run.response_text(candidate))

    %{
      "same_definition" => base.definition_hash == candidate.definition_hash,
      "same_fixture" => base.fixture_id == candidate.fixture_id,
      "request" => request_changes(base.request, candidate.request),
      "response" => response_ops,
      "response_summary" => Atelier.TextDiff.summary(response_ops),
      "latency" => %{"from" => base.latency_ms, "to" => candidate.latency_ms},
      "tokens" => %{"from" => base.token_usage, "to" => candidate.token_usage}
    }
  end

  # Two runs of the same definition against the same fixture have identical
  # requests, and saying "nothing changed" is the useful answer there — it is
  # what makes a spread of samples legible as a spread rather than as noise.
  defp request_changes(base, candidate) do
    keys = ["provider", "model", "params", "system", "tools"]

    for key <- keys,
        Map.get(base, key) != Map.get(candidate, key),
        do: %{"key" => key, "from" => Map.get(base, key), "to" => Map.get(candidate, key)}
  end

  @doc "Rate a run, or leave a note. Never touches the request or the response."
  @spec review(Run.t(), map(), Actor.t()) ::
          {:ok, Run.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def review(%Run{} = run, attrs, %Actor{} = actor) do
    # A rating and notes on a sample are what a case gets promoted from, so this
    # is authoring even though it writes no case.
    if Actor.can?(actor, :draft) do
      run
      |> Run.review_changeset(attrs)
      |> repo().update()
    else
      {:error, :forbidden}
    end
  end

  @doc "Every sibling sample of `run` — same subject, same definition, same fixture."
  @spec siblings(Run.t()) :: [Run.t()]
  def siblings(%Run{} = run) do
    repo().all(
      from(r in Run,
        where: ^Subject.where(Subject.of(run)),
        where: r.definition_hash == ^run.definition_hash and r.id != ^run.id,
        where: ^fixture_match(run.fixture_id),
        order_by: [asc: r.seq]
      )
    )
  end

  defp fixture_match(nil), do: dynamic([r], is_nil(r.fixture_id))
  defp fixture_match(id), do: dynamic([r], r.fixture_id == ^id)

  # `request` is still built and still recorded even for the agent modes: it is
  # the resolved prompt, model and tool schemas, which is what a reader wants to
  # see when asking what this run was actually given.
  defp execute(base, definition, input, request, opts) do
    mode = Keyword.get(opts, :mode, :replay)

    case refuse(definition, mode, opts) do
      nil -> dispatch(base, definition, input, request, mode, opts)
      reason -> insert(Map.merge(base, %{request: request, status: "error", error: reason}))
    end
  end

  @doc """
  Why `definition` may not be run in `mode`, or nil.

  Checked here rather than at the screen, because a screen is one way in. The two
  refusals are about different things: whether this person may make something
  happen at all, and whether these particular tools may ever be executed.
  """
  @spec refuse(Definition.t(), atom(), keyword()) :: String.t() | nil
  def refuse(definition, mode, opts) do
    # A host's own production run — a worker driving the engine — is
    # not a person at a screen, and the tools it executes are the tools
    # production executes. The host says so by passing `trusted: true`,
    # which nothing in the builder ever does. Nothing below applies to it.
    if Keyword.get(opts, :trusted, false) == true do
      nil
    else
      spend_refusal() || mode_refusal(definition, mode, opts)
    end
  end

  @doc "The sentence a run gets when this node may not spend, or nil."
  @spec spend_refusal() :: String.t() | nil
  def spend_refusal do
    if Config.spend?(),
      do: nil,
      else: "this node may not spend on a provider: the host's spend switch is off"
  end

  defp mode_refusal(definition, :integration, opts) do
    actor = Keyword.get(opts, :actor)
    dangerous = Tools.not_invocable(definition.tools)

    cond do
      not Actor.can?(actor, :execute) ->
        "running tools for real needs the execute permission"

      dangerous != [] ->
        "#{Enum.join(dangerous, ", ")} #{if length(dangerous) == 1, do: "has", else: "have"} " <>
          "effects and no declared sandbox, so #{if length(dangerous) == 1, do: "it", else: "they"} " <>
          "cannot be executed from here"

      true ->
        nil
    end
  end

  defp mode_refusal(_definition, _mode, _opts), do: nil

  defp dispatch(base, definition, input, request, mode, opts) do
    case Config.runtime() do
      nil ->
        insert(
          Map.merge(base, %{request: request, status: "error", error: "no runtime configured"})
        )

      runtime ->
        if mode in Map.get(runtime.capabilities(), :modes, []) do
          record(base, request, runtime.run(definition, input, Keyword.put(opts, :mode, mode)))
        else
          insert(
            Map.merge(base, %{
              request: request,
              status: "error",
              error: "this node cannot run in #{mode} mode"
            })
          )
        end
    end
  end

  # An interrupt is a completed run that stopped somewhere specific, not a
  # failure: the agent did exactly what it was told to do when it reached a tool
  # somebody has to approve.
  defp record(base, request, {:ok, execution}), do: insert(completed(base, request, execution))

  defp record(base, request, {:interrupt, execution, interrupt_data}) do
    base
    |> completed(request, execution)
    |> Map.merge(%{status: "interrupted", error: describe(interrupt_data)})
    |> insert()
  end

  defp record(base, request, {:error, reason}) do
    insert(Map.merge(base, %{request: request, status: "error", error: describe(reason)}))
  end

  defp completed(base, request, execution) do
    Map.merge(base, %{
      request: request,
      status: "completed",
      mode: to_string(execution[:mode] || :replay),
      response: execution[:final_message] || %{},
      execution: stringify_execution(execution),
      token_usage: execution[:token_usage] || %{},
      latency_ms: execution[:latency_ms]
    })
  end

  # Stored as a plain JSON-safe map: the column is `:map`, and an atom-keyed
  # struct-ish thing that round-trips as string keys is how two readers of the
  # same row end up disagreeing about which it is.
  defp stringify_execution(execution) do
    %{
      "mode" => to_string(execution[:mode] || :replay),
      "interactions" => execution[:interactions] || [],
      "middleware" => execution[:middleware] || [],
      "stubbed_tools" => execution[:stubbed_tools] || [],
      "state" => execution[:state] || %{}
    }
  end

  @doc false
  # Insert a run row directly. For the tool runner and the engine, which produce a
  # result without going through a chat model.
  def insert(attrs) do
    case attrs[:id] && repo().get(Run, attrs[:id]) do
      nil ->
        %Run{id: attrs[:id]}
        |> Run.changeset(Map.delete(attrs, :id))
        |> repo().insert()

      # The engine claims a node by inserting its run row, then runs it. That
      # row *is* the node's run, so this records into it rather than leaving a
      # claim and a result side by side pretending to be two things.
      existing ->
        existing
        |> Run.changeset(Map.drop(attrs, [:id, :seq]))
        |> repo().update()
    end
  end

  @doc false
  # The one sanctioned update: a composition run is opened before its nodes
  # run and closed once when they are done. Everything else is append-only.
  def close(%Run{} = run, attrs) do
    run
    |> Run.changeset(attrs)
    |> repo().update()
  end

  @doc false
  def next_seq(%Subject{} = subject) do
    query = from(r in Run, where: ^Subject.where(subject), select: max(r.seq))
    (repo().one(query) || 0) + 1
  end

  @doc false
  def target_attrs(opts) do
    case Keyword.get(opts, :target) do
      {kind, ref} -> %{target_kind: to_string(kind), target_ref: ref && to_string(ref)}
      _ -> %{}
    end
  end

  defp resolve_input(%Fixture{} = fixture), do: {fixture.id, fixture.input}
  defp resolve_input(input) when is_map(input), do: {nil, input}

  # A re-run of an identical definition against an identical input is a sample,
  # and saying so in the label is what stops it reading as a separate finding.
  defp label_for(subject, definition, fixture_id) do
    hash = Definition.content_hash(definition)

    count =
      repo().one(
        from(r in Run,
          where: ^Subject.where(subject),
          where: r.definition_hash == ^hash and is_nil(r.iteration),
          where: ^fixture_match(fixture_id),
          select: count(r.id)
        )
      )

    if count > 0, do: "sample #{count + 1}", else: "run"
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)

  defp repo, do: Config.repo!()
end

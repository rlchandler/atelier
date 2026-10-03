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
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Subject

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

  # Running things — and recording what ran — lives with the code that runs
  # agents, which reaches the database through `Atelier.Store`.
  alias Atelier.Runs.Execution

  defdelegate run(subject_or_id, definition, fixture_or_input, opts \\ []), to: Execution
  defdelegate batch(subject_or_id, definition, inputs, opts \\ []), to: Execution
  defdelegate fork(run, definition, opts \\ []), to: Execution
  defdelegate refuse(definition, mode, opts), to: Execution
  defdelegate spend_refusal(), to: Execution
  defdelegate captured_definition(agent_key, request), to: Execution
  defdelegate target_attrs(opts), to: Execution
  @doc false
  defdelegate insert(attrs), to: Execution
  @doc false
  defdelegate close(run, attrs), to: Execution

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

  defp repo, do: Config.repo!()
end

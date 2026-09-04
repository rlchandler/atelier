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

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Request
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Tools

  @doc "Runs for an agent, newest first."
  @spec list(String.t(), keyword()) :: [Run.t()]
  def list(agent_id, opts \\ []) do
    query = from(r in Run, where: r.agent_id == ^agent_id, order_by: [desc: r.seq])

    query =
      case Keyword.get(opts, :limit) do
        nil -> query
        limit -> from(r in query, limit: ^limit)
      end

    repo().all(query)
  end

  @doc "One run by id, or nil."
  @spec get(String.t()) :: Run.t() | nil
  def get(id), do: repo().get(Run, id)

  @doc """
  Run `definition` against `fixture` and record the result.

  Options:

    * `:model` — override the definition's model spec, which is how one fixture
      is run across several models at once
    * `:label` — a name for this run
    * `:parent_run_id` — records that this run forked from another
    * `:version_id` — the version this definition came from, when it has one
    * `:mode` — `:replay` (default), `:stubbed`, or `:integration`
    * `:tool_stubs` — what each tool returns, for `:stubbed`
    * `:middleware` — per-run overrides of the definition's stack

  A failure to build the request is recorded as an errored run rather than
  returned as a bare error: an attempt that failed because a required context
  variable was missing is a result worth keeping, and dropping it means the same
  mistake gets made again with nothing to show for the first time.
  """
  @spec run(String.t(), Definition.t(), Fixture.t() | map(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def run(agent_id, %Definition{} = definition, fixture_or_input, opts \\ []) do
    {fixture_id, input} = resolve_input(fixture_or_input)

    base = %{
      agent_id: agent_id,
      version_id: Keyword.get(opts, :version_id),
      definition_hash: Definition.content_hash(definition),
      fixture_id: fixture_id,
      seq: next_seq(agent_id),
      label: Keyword.get(opts, :label) || label_for(agent_id, definition, fixture_id),
      parent_run_id: Keyword.get(opts, :parent_run_id)
    }

    case Request.build(definition, input, opts) do
      {:ok, request} ->
        execute(base, definition, input, request, opts)

      {:error, reason} ->
        insert(Map.merge(base, %{request: %{}, status: "error", error: describe(reason)}))
    end
  end

  @doc """
  Run one definition against several fixtures, or one fixture across several
  models — the two shapes of a batch.

  Sequential on purpose. These are real provider calls that cost real money, and
  a parallel batch that half-fails leaves a bill and an unclear picture.
  """
  @spec batch(String.t(), Definition.t(), [Fixture.t() | map()], keyword()) :: [Run.t()]
  def batch(agent_id, %Definition{} = definition, inputs, opts \\ []) do
    Enum.map(inputs, fn input ->
      case run(agent_id, definition, input, opts) do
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

    run(run.agent_id, definition, input, Keyword.put(opts, :parent_run_id, run.id))
  end

  @doc "The runs that forked from `run`, oldest first."
  @spec children(Run.t()) :: [Run.t()]
  def children(%Run{id: id, agent_id: agent_id}) do
    repo().all(
      from(r in Run,
        where: r.agent_id == ^agent_id and r.parent_run_id == ^id,
        order_by: [asc: r.seq]
      )
    )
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
  @spec review(Run.t(), map()) :: {:ok, Run.t()} | {:error, Ecto.Changeset.t()}
  def review(%Run{} = run, attrs) do
    run
    |> Run.review_changeset(attrs)
    |> repo().update()
  end

  @doc "Every sibling sample of `run` — same definition, same fixture."
  @spec siblings(Run.t()) :: [Run.t()]
  def siblings(%Run{} = run) do
    repo().all(
      from(r in Run,
        where:
          r.agent_id == ^run.agent_id and r.definition_hash == ^run.definition_hash and
            r.id != ^run.id,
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
  def refuse(definition, :integration, opts) do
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

  def refuse(_definition, _mode, _opts), do: nil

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

  defp insert(attrs) do
    %Run{}
    |> Run.changeset(attrs)
    |> repo().insert()
  end

  defp resolve_input(%Fixture{} = fixture), do: {fixture.id, fixture.input}
  defp resolve_input(input) when is_map(input), do: {nil, input}

  defp next_seq(agent_id) do
    query = from(r in Run, where: r.agent_id == ^agent_id, select: max(r.seq))
    (repo().one(query) || 0) + 1
  end

  # A re-run of an identical definition against an identical input is a sample,
  # and saying so in the label is what stops it reading as a separate finding.
  defp label_for(agent_id, definition, fixture_id) do
    hash = Definition.content_hash(definition)

    count =
      repo().one(
        from(r in Run,
          where: r.agent_id == ^agent_id and r.definition_hash == ^hash,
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

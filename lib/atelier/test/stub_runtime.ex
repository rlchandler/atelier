defmodule Atelier.Test.StubRuntime do
  @moduledoc """
  An `Atelier.Runtime` that records instead of spending.

  Runs are real provider calls, so exercising the loop against a live provider
  would be slow, flaky, and billed. This captures the request the builder
  assembled — which is the thing under test — and hands back a canned execution.

  It answers all three modes with the same canned turn. What it proves is that
  the builder assembled and recorded correctly, not what a mode does.

  Install it with `Atelier.Test.install_stub_runtime/1` rather than naming
  it directly.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Runtime

  alias Atelier.Request
  alias Atelier.Traces.Capture

  @impl Atelier.Runtime
  def capabilities, do: %{modes: Atelier.Runtime.modes(), interrupts: false, streaming: true}

  @impl Atelier.Runtime
  # Real construction, delegated to whatever runtime was configured before this
  # stub replaced it. This double exists to avoid *spending*, not to avoid
  # building an agent — and production paths build agents through the configured
  # runtime, so stubbing that out would break them in every test that installs
  # this.
  def build(definition, opts \\ []), do: base(:build, [definition, opts], {:error, :no_runtime})

  @impl Atelier.Runtime
  # Likewise delegated, and for the same reason. A stub stands in for a real
  # runtime; it does not stand in for a different *framework*. The definitions
  # under test name that framework's middleware and the publish gate checks
  # those names, so reporting an empty catalog here would block publishing
  # everything in every test that installs this.
  def middleware_catalog, do: base(:middleware_catalog, [], [])

  @impl Atelier.Runtime
  # And for the third time: where capture hooks into a turn is the framework's,
  # not the runtime's. A test that installs this still gets the entry the real
  # runtime would have run, which is what lets it assert that a turn asked to be
  # recorded without the turn costing anything.
  def capture_middleware(opts), do: base(:capture_middleware, [opts], nil)

  # The runtime this stub displaced, asked only for the things that are a
  # framework's rather than a runtime's.
  defp base(callback, args, default) do
    module = Application.get_env(:atelier, :__stub_runtime_base__)

    if Atelier.Config.exports?(module, callback, length(args)),
      do: apply(module, callback, args),
      else: default
  end

  @impl Atelier.Runtime
  def run(definition, input, opts \\ []) do
    mode = Keyword.get(opts, :mode, :replay)

    with {:ok, request} <- Request.build(definition, input, opts) do
      send(owner(), {:replay_request, request})

      case Keyword.get(stub_opts(), :result, :ok) do
        :ok ->
          definition
          |> answer(input, request, mode, opts)
          |> stream(opts)
          |> record(definition, request, opts)

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # A stub stands in for a runtime, and a runtime records. With capture on, a
  # stubbed run writes the same events a real one would — a trace started, the
  # request paired with what came back, and a final state — so a test can assert
  # on a composition's traces without a provider, a framework, or a bill.
  #
  # Nothing here is a fake of a *trace*: `Atelier.Traces.Capture` is the real
  # one, and the events go through `Atelier.Traces.Payload`'s shapes exactly as
  # an adapter's would.
  defp record({:ok, execution}, definition, request, opts) do
    if Atelier.Observability.capture?(opts) do
      trace_id = Ecto.UUID.generate()
      answer = execution.final_message || %{}

      meta =
        opts
        |> Keyword.take([:agent_id, :kind | Atelier.Correlation.names()])
        |> Map.new()
        |> Map.merge(%{
          trace_id: trace_id,
          agent_key: definition.agent_key,
          agent_id: Keyword.get(opts, :agent_id) || "stub",
          kind: to_string(Keyword.get(opts, :kind, "stub")),
          composition_run_id: Keyword.get(opts, :composition_run_id),
          node_run_id: Keyword.get(opts, :node_run_id),
          iteration: Keyword.get(opts, :iteration),
          node_label: Keyword.get(opts, :node_label),
          stream: Keyword.get(opts, :stream_id)
        })

      messages = request["messages"] || []

      Capture.emit(trace_id, "trace_started", %{
        "trace" => Capture.trace_meta(meta),
        "state" => %{"messages" => messages}
      })

      Capture.emit(trace_id, "llm_interaction", %{"request" => request, "response" => answer})

      Capture.emit(trace_id, "state_after", %{
        "messages" => messages ++ [Map.put(answer, "role", "assistant")],
        "final?" => true
      })
    end

    {:ok, execution}
  end

  defp record(other, _definition, _request, _opts), do: other

  # A runtime that streams hands `:on_event` the reply as it is written; the
  # stub does too, a word at a time, so a test can watch a stream without a
  # framework. Tool calls and results it was told to answer with are streamed
  # before the reply, in the order a real turn would make them.
  defp stream({:ok, execution} = result, opts) do
    case Keyword.get(opts, :on_event) do
      nil ->
        result

      on_event ->
        [interaction | _] = execution.interactions

        for call <- interaction["tool_calls"] || [] do
          on_event.({:tool_call, Map.take(call, ["name", "call_id", "arguments"])})
        end

        for tool_result <- interaction["tool_results"] || [] do
          on_event.(
            {:tool_result,
             tool_result
             |> Map.take(["name", "call_id", "result"])
             |> Map.put("ok?", not Map.get(tool_result, "is_error", false))}
          )
        end

        text = (execution.final_message || %{})["content"] || ""

        text
        |> String.split(~r/(?<= )/, trim: true)
        |> Enum.each(&on_event.({:delta, %{"text" => &1}}))

        on_event.({:message, %{"text" => text, "usage" => execution.token_usage}})
        result
    end
  end

  defp stream(other, _opts), do: other

  # `content:` is a string, or a function of the definition and the input — so
  # a chain's steps can each answer differently, and a stubbed step can say
  # what its tools "returned". The function may answer with a string, with
  # `%{content: text, tool_calls: [...], tool_results: [...]}`, or with
  # `{:error, reason}`.
  defp answer(definition, input, request, mode, opts) do
    case Keyword.get(stub_opts(), :content, "stub response") do
      fun when is_function(fun, 3) -> shape(fun.(definition, input, opts), request, mode)
      fun when is_function(fun, 2) -> shape(fun.(definition, input), request, mode)
      content -> shape(content, request, mode)
    end
  end

  defp shape({:error, reason}, _request, _mode), do: {:error, reason}

  defp shape(%{content: content} = answer, request, mode) do
    {:ok,
     execution(
       request,
       mode,
       content,
       Map.get(answer, :tool_calls, []),
       Map.get(answer, :tool_results, [])
     )}
  end

  defp shape(content, request, mode) when is_binary(content),
    do: {:ok, execution(request, mode, content, [], [])}

  defp execution(request, mode, content, tool_calls, tool_results) do
    message = %{"content" => content}

    %{
      mode: mode,
      interactions: [
        %{
          "request" => request,
          "response" => message,
          "tool_calls" => tool_calls,
          "tool_results" => tool_results,
          "token_usage" => %{"input" => 10, "output" => 5},
          "latency_ms" => 12
        }
      ],
      final_message: message,
      token_usage: %{"input" => 10, "output" => 5},
      latency_ms: 12
    }
  end

  defp owner, do: Application.get_env(:atelier, :__stub_runtime_owner__)
  defp stub_opts, do: Application.get_env(:atelier, :__stub_runtime_opts__, [])
end

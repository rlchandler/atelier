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

  @impl Atelier.Runtime
  def capabilities, do: %{modes: Atelier.Runtime.modes(), interrupts: false}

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
        :ok -> answer(definition, input, request, mode, opts)
        {:error, reason} -> {:error, reason}
      end
    end
  end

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

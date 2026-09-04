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
  # Real construction, delegated. This double exists to avoid *spending*, not to
  # avoid building an agent — and production paths build agents through the
  # configured runtime, so stubbing that out would break them in every test that
  # installs this.
  def build(definition, opts \\ []), do: Atelier.Runtime.Sagents.build(definition, opts)

  @impl Atelier.Runtime
  def run(definition, input, opts \\ []) do
    mode = Keyword.get(opts, :mode, :replay)

    with {:ok, request} <- Request.build(definition, input, opts) do
      send(owner(), {:replay_request, request})

      case Keyword.get(stub_opts(), :result, :ok) do
        :ok -> {:ok, execution(request, mode)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp execution(request, mode) do
    message = %{"content" => Keyword.get(stub_opts(), :content, "stub response")}

    %{
      mode: mode,
      interactions: [
        %{
          "request" => request,
          "response" => message,
          "tool_calls" => [],
          "tool_results" => [],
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

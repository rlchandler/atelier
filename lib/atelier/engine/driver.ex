defmodule Atelier.Engine.Driver do
  @moduledoc """
  The loop between nodes, with the decisions left to you.

  `Engine.run/3` drives a composition to its end and makes every decision
  itself. That is the right answer until one of those decisions is yours —
  where the run is stored, whether a gate has been approved, what a failure
  means, whether to retry now or park until morning. Implement this and the
  loop is still ours; the decisions become yours.

      defmodule MyApp.Build.Driver do
        use Atelier.Engine.Driver

        @impl true
        def composition_run(build), do: {:ok, Atelier.run(build.run_id)}

        @impl true
        def approved?(_run, node), do: MyApp.Approvals.granted?(node["id"])

        @impl true
        def on_failed(run, node, reason), do: MyApp.Build.fail(run, node, reason)
      end

      Atelier.Engine.Driver.drive(MyApp.Build.Driver, build)

  Replaces `Atelier.Chains.Driver`, with two differences that matter:
  `approved?/2` takes the node, because a gate holds its own node and approving
  one never opens another; and a pattern may declare events of its own, so a
  swarm can report a handoff without every driver learning that vocabulary.
  """

  alias Atelier.Engine
  alias Atelier.Schema.Run

  @typedoc "Whatever the host passes through: a struct, an id, a tuple."
  @type host :: term()

  @doc "The composition run this host is driving."
  @callback composition_run(host()) :: {:ok, Run.t()} | {:error, term()}

  @doc "Re-read the host's own record, if it keeps one."
  @callback reload(host()) :: host()

  @doc "Whether this node's gate has been approved. Per node, never per run."
  @callback approved?(run :: Run.t(), node :: map()) :: boolean()

  @doc "Who approved it, for the record."
  @callback approver(run :: Run.t(), node :: map()) :: term()

  @doc "A gate is holding the run. `drive/2` returns `{:ok, :gated}` after this."
  @callback on_gate(run :: Run.t(), node :: map()) :: any()

  @doc "Every node is done."
  @callback on_done(run :: Run.t()) :: any()

  @doc "A node failed. Answer `:retry` to run it again, anything else to stop."
  @callback on_failed(run :: Run.t(), node :: map(), reason :: term()) :: :retry | any()

  @doc "An event a pattern declared — `:handoff` for a swarm, `:critique` for a reflection."
  @callback on_event(event :: atom(), run :: Run.t(), payload :: map()) :: any()

  @optional_callbacks reload: 1,
                      approved?: 2,
                      approver: 2,
                      on_gate: 2,
                      on_done: 1,
                      on_failed: 3,
                      on_event: 3

  defmacro __using__(_opts) do
    quote do
      @behaviour Atelier.Engine.Driver

      @impl true
      def reload(host), do: host

      @impl true
      def approved?(_run, _node), do: false

      @impl true
      def approver(_run, _node), do: nil

      @impl true
      def on_gate(_run, _node), do: :ok

      @impl true
      def on_done(_run), do: :ok

      @impl true
      def on_failed(_run, _node, _reason), do: :stop

      @impl true
      def on_event(_event, _run, _payload), do: :ok

      defoverridable reload: 1,
                     approved?: 2,
                     approver: 2,
                     on_gate: 2,
                     on_done: 1,
                     on_failed: 3,
                     on_event: 3
    end
  end

  @doc """
  Drive `host`'s composition run to its end, its gate, or its failure.

  A gate stops the loop unless the driver says it is approved, in which case
  the approval is recorded against that node and the run goes on. Approving one
  gate never opens another.
  """
  @spec drive(module(), host(), keyword()) :: {:ok, :done | :gated} | {:error, term()}
  def drive(module, host, opts \\ []) do
    with {:ok, run} <- module.composition_run(host), do: loop(module, host, run, opts)
  end

  defp loop(module, host, run, opts) do
    case Engine.advance(run, opts) do
      {:advanced, next} ->
        loop(module, module.reload(host), next, opts)

      {:done, finished} ->
        module.on_done(finished)
        {:ok, :done}

      {:gated, gated, node} ->
        if module.approved?(gated, node) do
          {:ok, approved} = Engine.approve(gated, node, module.approver(gated, node))
          loop(module, module.reload(host), approved, opts)
        else
          module.on_gate(gated, node)
          {:ok, :gated}
        end

      {:failed, failed, node, reason} ->
        case module.on_failed(failed, node, reason) do
          :retry -> loop(module, module.reload(host), Engine.retry(failed), opts)
          _stop -> {:error, reason}
        end
    end
  end
end

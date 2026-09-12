defmodule Atelier.Chains.Driver do
  @moduledoc """
  The loop that runs a chain to its end, with the decisions left to you.

      defmodule MyApp.BuildDriver do
        use Atelier.Chains.Driver

        @impl true
        def chain_run(run), do: MyApp.Builds.chain_run_for(run)

        @impl true
        def reload(run), do: MyApp.Builds.get!(run.id)

        @impl true
        def approved?(run), do: MyApp.Builds.approved?(run.host)

        @impl true
        def approver(run), do: %{id: run.host.approved_by_user_id}

        @impl true
        def on_gate(run, step), do: MyApp.Builds.awaiting_approval(run.host, step["name"])

        @impl true
        def on_done(run), do: MyApp.Builds.complete(run.host)

        @impl true
        def on_failed(run, _step, reason), do: {:stop, reason}
      end

      MyApp.BuildDriver.drive(build)

  ## What this is, next to `Atelier.Chains.Host`

  They divide at the step boundary. `Atelier.Chains.Host` is what happens
  *inside* a step — the context its prompt reads, the options its agent is
  built with, whether its output verifies. This is what happens *between* them:
  keep going, park for a person, finish, give up.

  A host needs the second as much as the first, and it is the part everybody
  writes the same way — advance until something stops you, approve and carry on
  if a person already said yes, reopen the run so a retry resumes at the failed
  step rather than finding a chain that gave up. Getting any of those subtly
  wrong is a chain that silently stops halfway.

  ## It does not know about your queue

  `drive/2` is an ordinary function call. Run it from an Oban worker, a `Task`,
  a `GenServer`, or a test. The library has no queue dependency and is not going
  to acquire one, so anything about attempts and backoff belongs to the caller
  and reaches the callbacks through `drive/2`'s second argument.

      def perform(%Oban.Job{args: %{"run_id" => id}} = job) do
        MyApp.Builds.get!(id) |> MyApp.BuildDriver.drive(job)
      end

      # and in the callback
      def on_failed(%{context: %Oban.Job{attempt: a, max_attempts: a}}, _step, reason),
        do: {:stop, reason}

      def on_failed(_run, _step, reason), do: {:retry, reason}

  ## The struct

  Every callback takes a `%Atelier.Chains.Driver{}`:

    * `:host` — whatever you passed to `drive/2`. Your run row, usually.
    * `:chain_run` — the `Atelier.Schema.Run` the chain is executing as.
    * `:context` — `drive/2`'s second argument, unchanged.
  """

  alias Atelier.Schema.Run

  defstruct [:host, :chain_run, :context]

  @type t :: %__MODULE__{host: term(), chain_run: Run.t() | nil, context: term()}

  @doc """
  The chain run for this host value — found, or started.

  The only required callback, because it is the only one with no sensible
  default: nothing here knows how your rows relate to a chain run.
  """
  @callback chain_run(host :: term()) :: {:ok, Run.t()} | {:error, term()}

  @doc """
  Re-read the host value between steps.

  A step may have changed the row this is driving — approved it, cancelled it,
  written a result onto it — and the callbacks after it should see that rather
  than a copy taken before the chain started. Defaults to returning what it was
  given, which is right for a host value that cannot go stale.
  """
  @callback reload(host :: term()) :: term()

  @doc """
  Whether a person has approved this run past a gate it has reached.

  Called when the chain stops at a gate. `true` approves and carries on in the
  same pass, which is what makes "approve" in a browser resume a parked build.
  Defaults to `false`: a gate nobody taught this about should hold, not open.
  """
  @callback approved?(run :: t()) :: boolean()

  @doc """
  Who approved it, recorded against the run.

  Anything with an `id`. Only called when `approved?/1` says yes.
  """
  @callback approver(run :: t()) :: term()

  @doc """
  The chain has stopped at a gate and nobody has approved it.

  Where you mark your own row as waiting, and tell somebody. `drive/2` returns
  `{:ok, :gated}` afterwards — the chain is parked, not failed, and calling
  `drive/2` again is how it resumes.
  """
  @callback on_gate(run :: t(), step :: map()) :: term()

  @doc "Every step is done. `drive/2` returns `{:ok, :done}` afterwards."
  @callback on_done(run :: t()) :: term()

  @doc """
  A step failed. Decide whether this is the end of it.

  `{:retry, reason}` reopens the chain run, so the next `drive/2` resumes at
  the failed step rather than finding a chain that has given up — return it
  when something outside will call again. `{:stop, reason}` leaves the run
  failed.

  Either way `drive/2` returns `{:error, reason}`, because a caller that can
  retry usually signals that by failing. Defaults to `{:stop, reason}`, since a
  driver that retried by default would retry forever.
  """
  @callback on_failed(run :: t(), step :: map(), reason :: term()) ::
              {:retry, term()} | {:stop, term()}

  @optional_callbacks reload: 1, approved?: 1, approver: 1, on_gate: 2, on_done: 1, on_failed: 3

  @doc false
  defmacro __using__(_opts) do
    quote do
      @behaviour Atelier.Chains.Driver

      @doc """
      Run this chain until it finishes, parks at a gate, or fails.

      `context` is handed to every callback untouched.
      """
      @spec drive(term(), term()) :: {:ok, :done | :gated} | {:error, term()}
      def drive(host, context \\ nil),
        do: Atelier.Chains.Driver.drive(__MODULE__, host, context)

      @impl true
      def reload(host), do: host

      @impl true
      def approved?(_run), do: false

      @impl true
      def approver(_run), do: nil

      @impl true
      def on_gate(_run, _step), do: :ok

      @impl true
      def on_done(_run), do: :ok

      @impl true
      def on_failed(_run, _step, reason), do: {:stop, reason}

      defoverridable reload: 1, approved?: 1, approver: 1, on_gate: 2, on_done: 1, on_failed: 3
    end
  end

  @doc """
  Drive a chain with `module`'s callbacks.

  `use Atelier.Chains.Driver` generates a `drive/2` that calls this; it is here
  for a caller holding the module in a variable.
  """
  @spec drive(module(), term(), term()) :: {:ok, :done | :gated} | {:error, term()}
  def drive(module, host, context \\ nil) do
    run = %__MODULE__{host: host, context: context}

    case module.chain_run(host) do
      {:ok, %Run{} = chain_run} -> loop(module, %{run | chain_run: chain_run})
      {:error, reason} -> failed(module, run, %{}, reason)
      other -> failed(module, run, %{}, {:bad_chain_run, other})
    end
  end

  # One step at a time rather than a `run/3`, because every outcome between
  # steps is a decision the host may want: this is where a gate parks and where
  # a failure is classified.
  defp loop(module, run) do
    case Atelier.Chains.Runner.advance(run.chain_run) do
      {:advanced, chain_run} ->
        loop(module, refresh(module, run, chain_run))

      {:gated, chain_run, step} ->
        gated(module, refresh(module, run, chain_run), step)

      {:done, chain_run} ->
        done(module, refresh(module, run, chain_run))

      {:failed, chain_run, step, reason} ->
        failed(module, refresh(module, run, chain_run), step, reason)
    end
  end

  defp gated(module, run, step) do
    if module.approved?(run) do
      {:ok, chain_run} = Atelier.Chains.Runner.approve(run.chain_run, module.approver(run))
      loop(module, %{run | chain_run: chain_run})
    else
      module.on_gate(run, step)
      {:ok, :gated}
    end
  end

  defp done(module, run) do
    module.on_done(run)
    {:ok, :done}
  end

  defp failed(module, run, step, reason) do
    case module.on_failed(run, step, reason) do
      {:retry, answer} ->
        if run.chain_run, do: Atelier.Chains.Runner.retry(run.chain_run)
        {:error, answer}

      {:stop, answer} ->
        {:error, answer}

      other ->
        raise ArgumentError,
              "#{inspect(module)}.on_failed/3 must return {:retry, reason} or " <>
                "{:stop, reason}, got: #{inspect(other)}"
    end
  end

  defp refresh(module, run, chain_run),
    do: %{run | host: module.reload(run.host), chain_run: chain_run}
end

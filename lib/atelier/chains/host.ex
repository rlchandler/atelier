defmodule Atelier.Chains.Host do
  @moduledoc """
  What a host adds to a chain run: context, agent options, verification, and
  the things that happen around a step.

  A chain runner decides *what a step is asked and when the chain advances*.
  Everything else — where the working directory is, which model profile a
  step uses, whether the files a step wrote are all there, who to tell that a
  step started — is the host's, and reaches the runner through this
  behaviour. The line is "would a builder test need it to be faithful": a
  directive the model reads is part of the test, a chat card is not.

  Every callback is optional and defaults to doing nothing, so a host that
  wants only the runner's sequencing configures nothing. The test suite runs
  chains with no host at all.

      config :atelier, chain_host: MyApp.ChainHost

  ## The callbacks

    * `step_context/2` — values for the step's declared context variables, on
      top of the fixture's. A chain step that references `{{workdir}}` gets
      it from here in production, and from the fixture in a test.
    * `build_opts/2` — options for `Atelier.Runtime.build/2`: a model the
      host already built, tools bound through its own registry, `tool_context`,
      `extra_middleware`, `callbacks`. In stubbed and replay modes the runner
      drops a `:tools` override, so a test never binds a real implementation.
    * `verify/3` — the host's completeness check for a step that declares
      `verify`, by name. `{:error, text}` fails the step, or repairs it when
      the step declares `repair`; the text is appended to the repair prompt,
      so it should say what to fix.
    * `on_step/4` — `:started`, `:completed`, `:failed`, `:repairing`, with
      the chain run, the step, and a payload. Streaming, chat, and anything
      else that watches a run hangs off this.
  """

  alias Atelier.Schema.Run

  @callback step_context(chain_run :: Run.t(), step :: map()) :: map()
  @callback build_opts(chain_run :: Run.t(), step :: map()) :: keyword()
  @callback verify(chain_run :: Run.t(), step :: map(), name :: String.t()) ::
              :ok | {:error, String.t()}
  @callback on_step(
              event :: :started | :completed | :failed | :repairing,
              chain_run :: Run.t(),
              step :: map(),
              payload :: map()
            ) :: term()

  @doc """
  The verifications `verify/3` implements, for the step editor to offer.

  A name and a sentence each. Without this the editor takes any name and the
  publish gate cannot say whether it means anything; with it a step can only
  name a check that exists.
  """
  @callback verifications() :: [%{name: String.t(), description: String.t()}]

  @optional_callbacks step_context: 2, build_opts: 2, verify: 3, on_step: 4, verifications: 0

  @doc "The configured host module, or nil."
  @spec impl() :: module() | nil
  def impl, do: Atelier.Config.chain_host()

  @doc false
  def step_context(run, step), do: call(:step_context, [run, step], %{}) || %{}

  @doc false
  def build_opts(run, step), do: call(:build_opts, [run, step], []) || []

  @doc false
  # A step that declares a verification nobody implements is a step whose
  # completeness cannot be checked, and saying so beats a silent pass.
  def verify(run, step, name) do
    case impl() do
      nil ->
        {:error, "no chain host implements verify #{inspect(name)}"}

      module ->
        if function_exported?(module, :verify, 3),
          do: module.verify(run, step, name),
          else: {:error, "#{inspect(module)} does not implement verify #{inspect(name)}"}
    end
  end

  @doc false
  def on_step(event, run, step, payload), do: call(:on_step, [event, run, step, payload], :ok)

  @doc "The verifications the host offers, or `[]` when it has not said."
  @spec verifications() :: [%{name: String.t(), description: String.t()}]
  def verifications do
    case call(:verifications, [], []) do
      list when is_list(list) ->
        Enum.filter(list, &(is_map(&1) and is_binary(&1[:name]) and &1[:name] != ""))

      _ ->
        []
    end
  end

  defp call(fun, args, default) do
    case impl() do
      nil ->
        default

      module ->
        Code.ensure_loaded?(module)

        if function_exported?(module, fun, length(args)),
          do: apply(module, fun, args),
          else: default
    end
  end
end

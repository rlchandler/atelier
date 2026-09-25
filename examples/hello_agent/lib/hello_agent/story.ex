defmodule HelloAgent.Story do
  @moduledoc """
  The `story` chain: an outline, then — once somebody approves it — a story.

  A chain is an ordered pipeline of agents that the builder versions as one
  thing. This module is how a host drives one from its own code: open a run,
  advance it until it parks at a gate or finishes, record an approval, and
  carry on. The loop is a few lines because the record of which steps are done
  lives on the chain run, not here.

  A production host with a job queue would implement `Atelier.Chains.Driver`
  instead and get the loop for free. This is the loop written out, so it can
  be read.
  """

  alias Atelier.Actor

  @chain_key "story"

  @doc "The key the chain is adopted under."
  def chain_key, do: @chain_key

  @doc """
  Open a run for `topic`, without running anything yet.

  `:integration` so each step's agent runs for real, and `trusted: true`
  because this is the host's own run rather than somebody at the builder.
  """
  @spec start(String.t(), Actor.t()) :: {:ok, Atelier.Schema.Run.t()} | {:error, term()}
  def start(topic, %Actor{} = actor) do
    case Atelier.chain(@chain_key) do
      nil ->
        {:error, :no_such_chain}

      chain ->
        Atelier.start_chain(
          chain,
          %{"messages" => [%{"role" => "user", "content" => topic}]},
          mode: :integration,
          trusted: true,
          actor: actor,
          label: topic
        )
    end
  end

  @doc """
  Run steps until the chain parks at a gate, finishes, or fails.

  Each `advance_chain/1` runs one step. Going round again after `:advanced`
  is the whole loop.
  """
  @spec advance(Atelier.Schema.Run.t()) ::
          {:gated, Atelier.Schema.Run.t(), map()}
          | {:done, Atelier.Schema.Run.t()}
          | {:failed, Atelier.Schema.Run.t(), map(), String.t()}
  def advance(chain_run) do
    case Atelier.advance_chain(chain_run) do
      {:advanced, chain_run} -> advance(chain_run)
      outcome -> outcome
    end
  end

  @doc "Record that `actor` approved the run past its gate. `advance/1` then runs on."
  @spec approve(Atelier.Schema.Run.t(), Actor.t()) ::
          {:ok, Atelier.Schema.Run.t()} | {:error, term()}
  def approve(chain_run, %Actor{} = actor), do: Atelier.approve_chain(chain_run, actor)

  @doc "The steps a run has completed so far: name and what the step answered."
  @spec steps(Atelier.Schema.Run.t()) :: [%{name: String.t(), output: String.t()}]
  def steps(chain_run) do
    (chain_run.execution["steps"] || [])
    |> Enum.sort_by(& &1["position"])
    |> Enum.map(&%{name: &1["name"], output: &1["output"] || ""})
  end
end

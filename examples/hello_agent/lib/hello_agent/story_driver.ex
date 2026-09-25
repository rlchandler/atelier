defmodule HelloAgent.StoryDriver do
  @moduledoc """
  The `story` chain, driven by `Atelier.Chains.Driver`.

  This is `HelloAgent.Story` with the loop taken out. That module advances the
  chain itself and hands each outcome back to its caller; this one implements
  the driver's callbacks and lets `drive/2` do the advancing, the parking at
  the gate, and the approving. What is left is only the decisions a host has
  to make: which chain run a request is, whether somebody approved it, and
  what to write on the request when the chain parks, finishes, or fails.

  `drive/2` runs until the chain stops. Called on a new request it opens the
  run and advances to the gate; called again after `HelloAgent.Stories.approve/2`
  it sees the approval, approves the run, and advances to the end. Same
  function both times — which is what lets a job queue call it on every
  attempt without knowing where the chain got to.
  """

  use Atelier.Chains.Driver

  alias HelloAgent.Stories

  @chain_key "story"

  @doc "The key the chain is adopted under. The same chain `HelloAgent.Story` drives."
  def chain_key, do: @chain_key

  # The chain run this request is executing as: the one it already has, or a
  # new one, opened the same way HelloAgent.Story opens it.
  @impl true
  def chain_run(%{run_id: run_id}) when is_binary(run_id) do
    case Atelier.run(run_id) do
      nil -> {:error, :no_such_run}
      run -> {:ok, run}
    end
  end

  def chain_run(%{id: id, topic: topic}) do
    with {:ok, chain} <- chain(),
         {:ok, run} <-
           Atelier.start_chain(
             chain,
             %{"messages" => [%{"role" => "user", "content" => topic}]},
             mode: :integration,
             trusted: true,
             label: topic
           ) do
      Stories.update(id, run_id: run.id, status: :running)
      {:ok, run}
    end
  end

  # A step may have taken a while; read the request as it is now, not as it
  # was when the drive started.
  @impl true
  def reload(%{id: id}), do: Stories.get(id)

  @impl true
  def approved?(%{host: %{approved_by: approved_by}}), do: is_binary(approved_by)

  @impl true
  def approver(%{host: %{approved_by: approved_by}}), do: %{id: approved_by}

  @impl true
  def on_gate(%{host: %{id: id}}, _step), do: Stories.update(id, status: :awaiting_approval)

  @impl true
  def on_done(%{host: %{id: id}}), do: Stories.update(id, status: :done)

  # Nothing outside will call again, so a failure is final. A job queue would
  # return {:retry, reason} while it had attempts left.
  @impl true
  def on_failed(%{host: %{id: id}}, step, reason) do
    message = "#{step["name"] || "chain"}: #{inspect(reason)}"
    Stories.update(id, status: :failed, error: message)
    {:stop, message}
  end

  defp chain do
    case Atelier.chain(@chain_key) do
      nil -> {:error, :no_such_chain}
      chain -> {:ok, chain}
    end
  end
end

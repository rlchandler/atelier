defmodule HelloAgent.StoryDriver do
  @moduledoc """
  The `story` composition, driven by `Atelier.Engine.Driver`.

  This is `HelloAgent.Story` with the loop taken out. That module advances the
  composition itself and hands each outcome back to its caller; this one
  implements the driver's callbacks and lets `drive/2` do the advancing, the
  parking at the gate, and the approving. What is left is only the decisions a
  host has to make: which run a request is, whether somebody approved it, and
  what to write on the request when the composition parks, finishes, or fails.

  `drive/2` runs until the composition stops. Called on a new request it opens
  the run and advances to the gate; called again after
  `HelloAgent.Stories.approve/2` it sees the approval, approves the node, and
  advances to the end. Same function both times — which is what lets a job
  queue call it on every attempt without knowing where the run got to.
  """

  use Atelier.Engine.Driver

  alias HelloAgent.Stories

  @composition_key "story"

  @doc "The key the composition is adopted under. The same one `HelloAgent.Story` drives."
  def composition_key, do: @composition_key

  # The run this request is executing as: the one it already has, or a new one,
  # opened the same way HelloAgent.Story opens it.
  @impl true
  def composition_run(%{run_id: run_id}) when is_binary(run_id) do
    case Atelier.run(run_id) do
      nil -> {:error, :no_such_run}
      run -> {:ok, run}
    end
  end

  def composition_run(%{id: id, topic: topic}) do
    with {:ok, version} <- version(),
         {:ok, run} <-
           Atelier.start_composition(
             version,
             %{"messages" => [%{"role" => "user", "content" => topic}]},
             mode: :integration,
             trusted: true,
             label: topic
           ) do
      Stories.update(id, run_id: run.id, status: :running)
      {:ok, run}
    end
  end

  # A node may have taken a while; read the request as it is now, not as it was
  # when the drive started.
  @impl true
  def reload(%{id: id}), do: Stories.get(id)

  # Per node, because a gate holds its own node. This composition has one gate,
  # so the request records one approval; a host with several would key them by
  # `node["id"]`.
  @impl true
  def approved?(%{approved_by: approved_by}, _run, _node), do: is_binary(approved_by)

  @impl true
  def approver(%{approved_by: approved_by}, _run, _node), do: %{id: approved_by}

  @impl true
  def on_gate(%{id: id}, _run, _node), do: Stories.update(id, status: :awaiting_approval)

  @impl true
  def on_done(%{id: id}, _run), do: Stories.update(id, status: :done)

  # Nothing outside will call again, so a failure is final. A job queue would
  # answer :retry while it had attempts left.
  @impl true
  def on_failed(%{id: id}, _run, node, reason) do
    message = "#{node["label"] || "composition"}: #{inspect(reason)}"
    Stories.update(id, status: :failed, error: message)
    :stop
  end

  defp version do
    case Atelier.composition_version(@composition_key) do
      nil -> {:error, :no_such_composition}
      version -> {:ok, version}
    end
  end
end

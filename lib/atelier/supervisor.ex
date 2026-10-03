defmodule Atelier.Supervisor do
  @moduledoc """
  What the library runs: the runner's processes (`Atelier.Runner.Supervisor` —
  the cache invalidator that keeps every node's definitions current, and the
  trace Collector that writes capture), and the assistant's turns.

  Always started, including when capture is off — the Collector is simply
  idle then, and one idle GenServer is not worth conditional supervision.

  Internal. The public API is `Atelier`; a host adds `Atelier` to its tree.
  """

  use Supervisor

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [
      Atelier.Runner.Supervisor,
      # Assistant turns run here: a provider call with tools, one per message.
      {Task.Supervisor, name: Atelier.Assistant.Tasks}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end

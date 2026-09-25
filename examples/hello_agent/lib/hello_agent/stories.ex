defmodule HelloAgent.Stories do
  @moduledoc """
  The host's own record of each story request: the topic, the chain run it
  became, who approved it, and where it got to.

  A real host keeps this as a database row — the build, the order, the ticket
  — and `Atelier.Chains.Driver` is written around exactly that: it re-reads
  the row between steps and asks it whether a person has approved. This is
  the smallest thing that plays that part. It is a map in an `Agent` rather
  than a table only because the example has no table to spare.
  """

  use Agent

  @type t :: %{
          id: String.t(),
          topic: String.t(),
          run_id: String.t() | nil,
          approved_by: String.t() | nil,
          status: :new | :running | :awaiting_approval | :done | :failed,
          error: String.t() | nil
        }

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @doc "A new request for `topic`, with no run yet."
  @spec create(String.t()) :: t()
  def create(topic) do
    request = %{
      id: "story-#{System.unique_integer([:positive])}",
      topic: topic,
      run_id: nil,
      approved_by: nil,
      status: :new,
      error: nil
    }

    put(request)
  end

  @doc "The current state of a request, or nil."
  @spec get(String.t()) :: t() | nil
  def get(id), do: Agent.get(__MODULE__, &Map.get(&1, id))

  @doc "Record that `actor` approved the request past its gate."
  @spec approve(String.t(), Atelier.Actor.t()) :: t()
  def approve(id, %Atelier.Actor{id: actor_id}), do: update(id, approved_by: actor_id)

  @doc "Write fields onto a request and return it."
  @spec update(String.t(), keyword()) :: t()
  def update(id, fields) do
    Agent.get_and_update(__MODULE__, fn requests ->
      updated = Map.merge(Map.fetch!(requests, id), Map.new(fields))
      {updated, Map.put(requests, id, updated)}
    end)
  end

  defp put(request) do
    Agent.update(__MODULE__, &Map.put(&1, request.id, request))
    request
  end
end

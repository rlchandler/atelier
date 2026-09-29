defmodule HelloAgent.Story do
  @moduledoc """
  The `story` composition: an outline, then — once somebody approves it — a
  story.

  A composition is an arrangement of agents that the builder versions as one
  thing. This one is a chain, which is the arrangement that is a line. This
  module is how a host drives one from its own code: open a run, advance it
  until it parks at a gate or finishes, record an approval, and carry on. The
  loop is a few lines because the record of which nodes are done lives on the
  composition run, not here.

  A production host with a job queue would implement `Atelier.Engine.Driver`
  instead and get the loop for free — `HelloAgent.StoryDriver` is that. This is
  the loop written out, so it can be read.
  """

  alias Atelier.Actor

  @composition_key "story"

  @doc "The key the composition is adopted under."
  def composition_key, do: @composition_key

  @doc """
  Open a run for `topic`, without running anything yet.

  `:integration` so each node's agent runs for real, and `trusted: true`
  because this is the host's own run rather than somebody at the builder.
  """
  @spec start(String.t(), Actor.t()) :: {:ok, Atelier.Schema.Run.t()} | {:error, term()}
  def start(topic, %Actor{} = actor) do
    case Atelier.composition_version(@composition_key) do
      nil ->
        {:error, :no_such_composition}

      version ->
        Atelier.start_composition(
          version,
          %{"messages" => [%{"role" => "user", "content" => topic}]},
          mode: :integration,
          trusted: true,
          actor: actor,
          label: topic
        )
    end
  end

  @doc """
  Run nodes until the composition parks at a gate, finishes, or fails.

  Each `advance_composition/1` runs the ready set. Going round again after
  `:advanced` is the whole loop.
  """
  @spec advance(Atelier.Schema.Run.t()) ::
          {:gated, Atelier.Schema.Run.t(), map()}
          | {:done, Atelier.Schema.Run.t()}
          | {:failed, Atelier.Schema.Run.t(), map(), String.t()}
  def advance(run) do
    case Atelier.advance_composition(run) do
      {:advanced, run} -> advance(run)
      outcome -> outcome
    end
  end

  @doc "Record that `actor` approved `node` past its gate. `advance/1` then runs on."
  @spec approve(Atelier.Schema.Run.t(), map(), Actor.t()) ::
          {:ok, Atelier.Schema.Run.t()} | {:error, term()}
  def approve(run, node, %Actor{} = actor), do: Atelier.approve_node(run, node, actor)

  @doc """
  The nodes a run has completed so far: label and what the node wrote.

  The run records completions by node id, because the id is the identity and
  the label is not. Reading them back means going through the version's
  topology — which is also where the order comes from, since a set of
  completions has none.
  """
  @spec nodes(Atelier.Schema.Run.t()) :: [%{name: String.t(), output: String.t()}]
  def nodes(run) do
    completed = run.execution["completed"] || %{}
    state = run.execution["state"] || %{}

    @composition_key
    |> Atelier.composition_version()
    |> topology_nodes()
    |> Enum.filter(&Map.has_key?(completed, &1["id"]))
    |> Enum.map(fn node ->
      %{name: node["label"], output: written(node, state)}
    end)
  end

  defp topology_nodes(nil), do: []
  defp topology_nodes(version), do: version.topology["nodes"] || []

  defp written(node, state) do
    node["writes"]
    |> List.wrap()
    |> Enum.map_join("\n\n", &to_string(Map.get(state, &1, "")))
  end
end

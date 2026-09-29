defmodule Atelier.Patterns do
  @moduledoc """
  The patterns this build knows: the shipped ones, plus the host's.

      config :atelier, patterns: [MyApp.Patterns.Swarm]

  A pattern is registered under the name it reports, and a host entry under a
  shipped name replaces it — which is how a host changes what "chain" means for
  its own compositions without forking the library.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Patterns.Chain
  alias Atelier.Patterns.Graph
  alias Atelier.Patterns.ParallelJudge
  alias Atelier.Patterns.Router

  # Ordered as a person meets them: the shape most compositions are, then the
  # two that name a decision, then the one that allows anything.
  @shipped [Chain, Router, ParallelJudge, Graph]

  @doc "Every known pattern module."
  @spec all() :: [module()]
  def all, do: Enum.uniq_by(host_patterns() ++ @shipped, & &1.name())

  @doc "The module for `name`, or nil."
  @spec get(String.t()) :: module() | nil
  def get(name) when is_binary(name), do: Enum.find(all(), &(&1.name() == name))
  def get(_name), do: nil

  @doc "Every pattern name, sorted."
  @spec names() :: [String.t()]
  def names, do: all() |> Enum.map(& &1.name()) |> Enum.sort()

  @doc "Whether `name` is a pattern this build can run."
  @spec known?(String.t()) :: boolean()
  def known?(name), do: get(name) != nil

  @doc """
  Every problem with `topology` under `pattern`: the universal rules first,
  then the pattern's own.
  """
  @spec problems(String.t(), map(), [String.t()]) :: [String.t()]
  def problems(name, topology, supplied \\ []) do
    universal = Atelier.Compositions.Topology.problems(topology, supplied)

    case get(name) do
      nil ->
        ["#{inspect(name)} is not a pattern this build knows" | universal]

      module ->
        case module.validate(topology) do
          :ok -> universal
          {:error, problems} -> universal ++ problems
        end
    end
  end

  defp host_patterns, do: Application.get_env(:atelier, :patterns, [])
end

defmodule Atelier.Compositions do
  @moduledoc """
  Compositions and their versions: reading, authoring, publishing.

  What `Atelier.Chains` was, for every pattern rather than one. A composition
  holds a key, a name and a pattern; each version holds a topology, frozen and
  hashed like an agent's definition.

  A version is validated against both sets of rules when it is created — what
  is true of every topology, and what is true of this pattern's shape — so an
  illegal arrangement is refused here rather than discovered by a run.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Definition
  alias Atelier.Config
  alias Atelier.Patterns
  alias Atelier.Schema.Composition
  alias Atelier.Schema.CompositionVersion

  @doc "Every composition, by key."
  @spec list() :: [Composition.t()]
  def list,
    do: Composition |> where([c], is_nil(c.archived_at)) |> order_by(asc: :key) |> repo().all()

  @doc "One composition by key, or nil."
  @spec get(String.t()) :: Composition.t() | nil
  def get(key) when is_binary(key), do: repo().get_by(Composition, key: key)

  @doc "One version by id, or nil."
  @spec version(String.t()) :: CompositionVersion.t() | nil
  def version(id) when is_binary(id), do: repo().get(CompositionVersion, id)

  @doc "Every version of a composition, newest first."
  @spec versions(Composition.t()) :: [CompositionVersion.t()]
  def versions(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> order_by(desc: :version)
    |> repo().all()
  end

  @doc "The live version of `key`, or nil."
  @spec active_version(String.t()) :: CompositionVersion.t() | nil
  def active_version(key) when is_binary(key) do
    case get(key) do
      %Composition{active_version_id: id} when is_binary(id) -> repo().get(CompositionVersion, id)
      _ -> nil
    end
  end

  @doc """
  Create a composition and its first version from an authored form.

  The pattern normalises what was authored into a topology, so a chain is still
  written as a list of steps.
  """
  @spec create(String.t(), String.t(), term(), keyword()) ::
          {:ok, Composition.t(), CompositionVersion.t()} | {:error, term()}
  def create(key, pattern_name, authored, opts \\ []) do
    with {:ok, module} <- pattern(pattern_name),
         {:ok, topology} <- module.normalise(authored) do
      repo().transaction(fn ->
        with {:ok, composition} <- insert_composition(key, pattern_name, opts),
             {:ok, version} <- create_version(composition, topology, opts) do
          {composition, version}
        else
          {:error, reason} -> repo().rollback(reason)
        end
      end)
      |> case do
        {:ok, {composition, version}} -> {:ok, composition, version}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Add a version to a composition, validated against its pattern.

  Each node is pinned to the agent version live at the moment the version is
  created, unless it says `follow_live`. That is what makes a published
  composition a frozen thing: publishing an agent afterwards changes what that
  agent does on its own and changes nothing this composition runs until it is
  republished. A node that asks to follow live is the deliberate exception.
  """
  @spec create_version(Composition.t(), map(), keyword()) ::
          {:ok, CompositionVersion.t()} | {:error, term()}
  def create_version(%Composition{} = composition, topology, opts \\ []) do
    supplied = Keyword.get_lazy(opts, :supplied, fn -> inherited_supplied(composition) end)
    topology = pin_nodes(topology)

    case Patterns.problems(composition.pattern, topology, supplied) do
      [] ->
        attrs = %{
          composition_id: composition.id,
          version: next_version(composition),
          status: Keyword.get(opts, :status, "draft"),
          pattern: composition.pattern,
          topology: topology,
          supplied: supplied,
          content_hash: Definition.content_hash(topology),
          changelog: Keyword.get(opts, :changelog)
        }

        %CompositionVersion{}
        |> CompositionVersion.changeset(attrs)
        |> repo().insert()

      problems ->
        {:error, {:illegal_topology, problems}}
    end
  end

  @doc "Make `version` the live one."
  @spec activate(Composition.t(), CompositionVersion.t()) ::
          {:ok, Composition.t()} | {:error, term()}
  def activate(%Composition{} = composition, %CompositionVersion{} = version) do
    composition
    |> Composition.changeset(%{active_version_id: version.id})
    |> repo().update()
  end

  @doc """
  What changed between two topologies, in the pattern's own vocabulary.

  A chain reports its steps in order; another pattern reports whatever its own
  shape makes meaningful. A pattern that does not implement `diff/2` gets the
  generic answer.
  """
  @spec diff(String.t(), map(), map()) :: [String.t()]
  def diff(pattern_name, before, now) do
    module = Patterns.get(pattern_name)

    if module && function_exported?(module, :diff, 2) do
      module.diff(before, now)
    else
      generic_diff(before, now)
    end
  end

  defp generic_diff(before, now) do
    was = MapSet.new(Atelier.Compositions.Topology.nodes(before), & &1["id"])
    is = MapSet.new(Atelier.Compositions.Topology.nodes(now), & &1["id"])

    added = MapSet.difference(is, was) |> MapSet.size()
    removed = MapSet.difference(was, is) |> MapSet.size()

    cond do
      added == 0 and removed == 0 -> []
      true -> ["#{added} node(s) added, #{removed} removed"]
    end
  end

  @doc "A composition's open draft version, or nil."
  @spec draft(Composition.t()) :: CompositionVersion.t() | nil
  def draft(%Composition{draft_version_id: nil}), do: nil
  def draft(%Composition{draft_version_id: id}), do: repo().get(CompositionVersion, id)

  @doc """
  The definition a node runs: the version it pins, or live when it pins none.
  """
  @spec resolve_node(CompositionVersion.t(), map()) ::
          {:ok, Atelier.Definition.t()} | {:error, term()}
  def resolve_node(%CompositionVersion{}, node) do
    opts = if version = node["agent_version"], do: [version: version], else: []

    {:ok, Atelier.Resolver.resolve(node["agent_key"], opts)}
  rescue
    error -> {:error, Exception.message(error)}
  end

  @doc "The definition the node with `agent_key` runs in `key`'s live version."
  @spec node_definition(String.t(), String.t()) :: Atelier.Definition.t() | nil
  def node_definition(key, agent_key) do
    with version when not is_nil(version) <- active_version(key),
         node when not is_nil(node) <-
           Enum.find(
             Atelier.Compositions.Topology.nodes(version.topology),
             &(&1["agent_key"] == agent_key)
           ),
         {:ok, definition} <- resolve_node(version, node) do
      definition
    else
      _ -> nil
    end
  end

  @doc "The definition the first node of a composition runs, or nil."
  @spec first_node_definition(Composition.t()) :: Atelier.Definition.t() | nil
  def first_node_definition(%Composition{} = composition) do
    with version when not is_nil(version) <- active_version(composition.key),
         [node | _] <- Atelier.Compositions.Topology.entry_nodes(version.topology),
         {:ok, definition} <- resolve_node(version, node) do
      definition
    else
      _ -> nil
    end
  end

  defp insert_composition(key, pattern, opts) do
    %Composition{}
    |> Composition.changeset(%{
      key: key,
      pattern: pattern,
      name: Keyword.get(opts, :name),
      description: Keyword.get(opts, :description)
    })
    |> repo().insert()
  end

  defp pattern(name) do
    case Patterns.get(name) do
      nil -> {:error, {:unknown_pattern, name, Patterns.names()}}
      module -> {:ok, module}
    end
  end

  # A node pinned already keeps its pin — a re-pin drops it first, and a node
  # that follows live is left alone so it keeps following.
  defp pin_nodes(topology) when is_map(topology) do
    case Atelier.Compositions.Topology.nodes(topology) do
      [] -> topology
      nodes -> Map.put(topology, "nodes", Enum.map(nodes, &pin_node/1))
    end
  end

  defp pin_nodes(topology), do: topology

  defp pin_node(%{"follow_live" => true} = node), do: node
  defp pin_node(%{"agent_version" => version} = node) when is_integer(version), do: node

  defp pin_node(node) do
    case Atelier.Definitions.active_definition(node["agent_key"]) do
      {:ok, _definition, version} -> Map.put(node, "agent_version", version.version)
      _ -> node
    end
  end

  # A new version of an existing composition is held to the contract the last
  # one recorded, unless the caller names a different one. The alternative —
  # defaulting to nothing supplied — refuses every re-pin and every draft off a
  # published version whose first node reads something the run hands in.
  defp inherited_supplied(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> order_by([v], desc: v.version)
    |> limit(1)
    |> select([v], v.supplied)
    |> repo().one() || []
  end

  defp next_version(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> select([v], max(v.version))
    |> repo().one()
    |> case do
      nil -> 1
      max -> max + 1
    end
  end

  defp repo, do: Config.repo!()
end

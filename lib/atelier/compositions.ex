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

  @doc "Add a version to a composition, validated against its pattern."
  @spec create_version(Composition.t(), map(), keyword()) ::
          {:ok, CompositionVersion.t()} | {:error, term()}
  def create_version(%Composition{} = composition, topology, opts \\ []) do
    supplied = Keyword.get(opts, :supplied, [])

    case Patterns.problems(composition.pattern, topology, supplied) do
      [] ->
        attrs = %{
          composition_id: composition.id,
          version: next_version(composition),
          status: Keyword.get(opts, :status, "draft"),
          pattern: composition.pattern,
          topology: topology,
          content_hash: Definition.content_hash(topology),
          changelog: Keyword.get(opts, :changelog)
        }

        %CompositionVersion{}
        |> CompositionVersion.changeset(attrs, supplied)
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

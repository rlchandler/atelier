defmodule Atelier.Definitions do
  @moduledoc """
  Reads and writes over agents and their versions.

  The write side is small and will stay small: versions are append-only, so there
  is no update path to write, and publishing is a separate concern that arrives
  with change requests. What is here is enough to adopt a code-defined agent,
  record a new version, and read back what is live.

  Every function takes the repo from `Atelier.Config` at call time rather
  than at compile time, so a host can reconfigure in tests without recompiling.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Version

  @doc "Every agent, newest activity first, with versions preloaded when asked."
  @spec list_agents(keyword()) :: [Agent.t()]
  def list_agents(opts \\ []) do
    query = from(a in Agent, order_by: [asc: a.key])

    query =
      if Keyword.get(opts, :include_archived, false),
        do: query,
        else: from(a in query, where: is_nil(a.archived_at))

    repo().all(query)
  end

  @doc "One agent by the host's key, or nil."
  @spec get_agent_by_key(String.t()) :: Agent.t() | nil
  def get_agent_by_key(key) when is_binary(key), do: repo().get_by(Agent, key: key)

  @doc "Every version of an agent, newest first."
  @spec versions(Agent.t() | String.t()) :: [Version.t()]
  def versions(%Agent{id: id}), do: versions_by_agent_id(id)

  def versions(key) when is_binary(key) do
    case get_agent_by_key(key) do
      nil -> []
      agent -> versions_by_agent_id(agent.id)
    end
  end

  defp versions_by_agent_id(agent_id) do
    repo().all(from(v in Version, where: v.agent_id == ^agent_id, order_by: [desc: v.version]))
  end

  @doc "One version by agent key and version number."
  @spec get_version(String.t(), pos_integer()) :: Version.t() | nil
  def get_version(key, version) when is_binary(key) and is_integer(version) do
    case get_agent_by_key(key) do
      nil -> nil
      agent -> repo().get_by(Version, agent_id: agent.id, version: version)
    end
  end

  @doc """
  The live definition for an agent, or `{:error, :not_found}`.

  Reads the agent's `active_version_id` rather than "the highest published
  version": which version is live is a decision someone made, not an arithmetic
  fact, and the two diverge the moment anyone rolls back.
  """
  @spec active_definition(String.t()) ::
          {:ok, Definition.t(), Version.t()} | {:error, :not_found | term()}
  def active_definition(key) when is_binary(key) do
    with %Agent{active_version_id: version_id} when not is_nil(version_id) <-
           get_agent_by_key(key),
         %Version{} = version <- repo().get(Version, version_id),
         {:ok, definition} <- Definition.from_map(version.definition) do
      {:ok, definition, version}
    else
      nil -> {:error, :not_found}
      %Agent{active_version_id: nil} -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Record a code-defined agent as version 1 and make it live.

  Adoption is byte-for-byte: the definition handed in is stored exactly as given,
  so adopting changes nothing about how the agent behaves. That is the point —
  it is the step that lets the resolver take over without anyone having to trust
  that the two paths agree, because the parity check can then compare them.

  Idempotent: adopting an agent that already exists returns the existing row
  rather than creating a second version that says the same thing.
  """
  @spec adopt(Definition.t(), keyword()) :: {:ok, Agent.t(), Version.t()} | {:error, term()}
  def adopt(%Definition{} = definition, opts \\ []) do
    case get_agent_by_key(definition.agent_key) do
      %Agent{active_version_id: id} = agent when not is_nil(id) ->
        {:ok, agent, repo().get(Version, id)}

      existing ->
        do_adopt(existing, definition, opts)
    end
  end

  defp do_adopt(existing, definition, opts) do
    repo().transaction(fn ->
      agent =
        existing ||
          insert!(%Agent{}, Agent, %{
            key: definition.agent_key,
            name: definition.name || definition.agent_key,
            description: definition.description,
            construction_path: Keyword.get(opts, :construction_path)
          })

      version =
        insert!(%Version{}, Version, %{
          agent_id: agent.id,
          version: next_version_number(agent.id),
          status: "published",
          definition: Definition.to_map(definition),
          content_hash: Definition.content_hash(definition),
          format_version: definition.format_version,
          origin: "adopted",
          changelog: Keyword.get(opts, :changelog, "Adopted from code"),
          published_at: DateTime.utc_now()
        })

      agent = insert!(agent, Agent, %{active_version_id: version.id})

      {agent, version}
    end)
    |> case do
      {:ok, {agent, version}} -> {:ok, agent, version}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Append a new version for an agent. Never mutates an existing one."
  @spec create_version(Agent.t(), Definition.t(), keyword()) ::
          {:ok, Version.t()} | {:error, term()}
  def create_version(%Agent{} = agent, %Definition{} = definition, opts \\ []) do
    attrs =
      opts
      |> Keyword.take([
        :status,
        :origin,
        :changelog,
        :parent_version_id,
        :source_environment,
        :source_version,
        :source_hash,
        :transferred_at
      ])
      |> Map.new()
      |> Map.merge(%{
        agent_id: agent.id,
        version: next_version_number(agent.id),
        definition: Definition.to_map(definition),
        content_hash: Definition.content_hash(definition),
        format_version: definition.format_version
      })

    %Version{}
    |> Version.changeset(attrs)
    |> repo().insert()
  end

  defp next_version_number(agent_id) do
    query = from(v in Version, where: v.agent_id == ^agent_id, select: max(v.version))
    (repo().one(query) || 0) + 1
  end

  defp insert!(struct, module, attrs) do
    struct
    |> module.changeset(attrs)
    |> repo().insert_or_update!()
  end

  defp repo, do: Config.repo!()
end

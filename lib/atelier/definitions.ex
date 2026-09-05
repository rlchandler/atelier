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

  alias Atelier.Actor
  alias Atelier.Actors
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Version

  @key_pattern ~r/^[a-z0-9][a-z0-9_.:\-]*$/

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

  @doc """
  Author a new agent: an agent row with no live version, and a version 1 draft
  held by the author.

  Everything after this is the path every existing agent takes — edit the
  draft, run it, open a change request, publish. The first publish is what
  gives the agent a live version; until then `active_definition/1` says
  `:not_found`, as it does for a key nobody adopted.

  `attrs` carries `key`, `name`, `description`, and either a starting
  definition's fields (`system_prompt`, `model`, `tools`) or nothing. Pass
  `from: %Definition{}` to start from a copy of another agent — its prompt,
  model, tools, middleware, output schema, and context variables, and none of
  its versions, runs, or cases.

  A key is what a host asks for, so it is checked the way a host would write
  it: lower case, starting with a letter or digit, and `_ . : -` inside.
  """
  @spec create_agent(map(), Actor.t(), keyword()) ::
          {:ok, Agent.t(), Version.t()} | {:error, term()}
  def create_agent(attrs, %Actor{} = actor, opts \\ []) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    key = attrs["key"] |> to_string() |> String.trim()

    cond do
      not Actor.can?(actor, :draft) -> {:error, :forbidden}
      not valid_key?(key) -> {:error, {:invalid_key, key}}
      get_agent_by_key(key) -> {:error, {:exists, key}}
      true -> do_create_agent(key, attrs, actor, opts)
    end
  end

  @doc "Whether `key` is a key a host could ask for."
  @spec valid_key?(term()) :: boolean()
  def valid_key?(key) when is_binary(key), do: Regex.match?(@key_pattern, key)
  def valid_key?(_key), do: false

  defp do_create_agent(key, attrs, actor, opts) do
    Actors.remember(actor)

    with {:ok, definition} <- starting_definition(key, attrs, opts) do
      repo().transaction(fn ->
        agent =
          insert!(%Agent{}, Agent, %{
            key: key,
            name: blank_to_nil(attrs["name"]) || key,
            description: blank_to_nil(attrs["description"]),
            construction_path: "authored"
          })

        draft =
          insert!(%Version{}, Version, %{
            agent_id: agent.id,
            version: 1,
            status: "draft",
            definition: Definition.to_map(definition),
            content_hash: Definition.content_hash(definition),
            format_version: definition.format_version,
            origin: "authored",
            changelog: Keyword.get(opts, :changelog, "Authored in the builder")
          })

        agent =
          insert!(agent, Agent, %{
            draft_version_id: draft.id,
            draft_held_by: actor.id,
            draft_held_at: DateTime.utc_now()
          })

        {agent, draft}
      end)
      |> case do
        {:ok, {agent, draft}} -> {:ok, agent, draft}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # A copy keeps what makes the source behave and drops what names it; a blank
  # one is the fields the form offers. Both get the locked middleware, because
  # nothing new can be authored without it.
  defp starting_definition(key, attrs, opts) do
    base =
      case Keyword.get(opts, :from) do
        %Definition{} = from ->
          {:ok, %{from | agent_key: key, name: nil, description: nil, metadata: %{}}}

        nil ->
          Definition.new(%{
            agent_key: key,
            system_prompt: attrs["system_prompt"] || "",
            model: model_from(attrs),
            tools: List.wrap(attrs["tools"]),
            middleware: []
          })
      end

    with {:ok, definition} <- base do
      missing = Atelier.Middleware.missing_locked(definition.middleware)

      {:ok,
       %{
         definition
         | name: blank_to_nil(attrs["name"]) || key,
           description: blank_to_nil(attrs["description"]),
           middleware: Enum.map(missing, &%{"name" => &1}) ++ definition.middleware
       }}
    end
  end

  defp model_from(attrs) do
    case attrs["model"] do
      %{} = model ->
        model

      _ ->
        %{}
        |> put_if("provider", blank_to_nil(attrs["provider"]))
        |> put_if("model", blank_to_nil(attrs["model_name"] || attrs["model"]))
    end
  end

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp blank_to_nil(value), do: value

  @doc """
  Archive an agent that was a mistake.

  Only while nothing is published: an agent with a live version has history
  worth keeping, and its versions are retired one at a time instead. The draft
  goes with it.
  """
  @spec archive_agent(Agent.t(), Actor.t()) :: {:ok, Agent.t()} | {:error, term()}
  def archive_agent(%Agent{} = agent, %Actor{} = actor) do
    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      not is_nil(agent.active_version_id) ->
        {:error, :published}

      true ->
        if agent.draft_version_id,
          do: repo().delete_all(from(v in Version, where: v.id == ^agent.draft_version_id))

        agent
        |> Agent.changeset(%{
          archived_at: DateTime.utc_now(),
          draft_version_id: nil,
          draft_held_by: nil,
          draft_held_at: nil
        })
        |> repo().update()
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

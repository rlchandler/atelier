defmodule Atelier.Chains do
  @moduledoc """
  Ordered pipelines of agents, versioned as a unit.

  ## Why a unit

  Each step of a chain is an ordinary agent with its own versions. It would be
  simpler to let a chain name its steps and have each float to whatever that
  agent is currently running — and it would make the question you ask after a bad
  run unanswerable. "Which combination did we ship" only has an answer if the
  combination was itself the thing recorded.

  So a chain version pins an agent version per step. Publishing a step's agent
  does not silently change any chain; it takes a new chain version, which is a
  deliberate act with a diff attached.

  ## The asymmetry with sub-agents

  Sub-agents follow live by default and pinning is opt-in. That is the opposite
  default, and on purpose: a chain is a pipeline authored and shipped whole,
  while a sub-agent is a shared component many parents delegate to. Pinning every
  parent would mean a shared fix either never ships or ships to some callers and
  not others.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Schema.Chain
  alias Atelier.Schema.ChainVersion

  @doc "Every chain, by key."
  @spec list() :: [Chain.t()]
  def list do
    repo().all(from(c in Chain, where: is_nil(c.archived_at), order_by: [asc: c.key]))
  end

  @doc "One chain by key, or nil."
  @spec get(String.t()) :: Chain.t() | nil
  def get(key) when is_binary(key), do: repo().get_by(Chain, key: key)

  @doc "Every version of a chain, newest first."
  @spec versions(Chain.t() | String.t()) :: [ChainVersion.t()]
  def versions(%Chain{id: id}), do: versions_by_id(id)

  def versions(key) when is_binary(key) do
    case get(key) do
      nil -> []
      chain -> versions_by_id(chain.id)
    end
  end

  defp versions_by_id(chain_id) do
    repo().all(
      from(v in ChainVersion, where: v.chain_id == ^chain_id, order_by: [desc: v.version])
    )
  end

  @doc "The live version of a chain, or nil."
  @spec active_version(String.t()) :: ChainVersion.t() | nil
  def active_version(key) do
    case get(key) do
      %Chain{active_version_id: id} when not is_nil(id) -> repo().get(ChainVersion, id)
      _ -> nil
    end
  end

  @doc """
  Adopt a chain from code, pinning each step to its agent's live version.

  Byte for byte, like agent adoption: the arrangement that already exists becomes
  version 1, so nothing changes and the two can be compared. Idempotent.
  """
  @spec adopt(String.t(), [map()], keyword()) ::
          {:ok, Chain.t(), ChainVersion.t()} | {:error, term()}
  def adopt(key, steps, opts \\ []) when is_binary(key) and is_list(steps) do
    case get(key) do
      %Chain{active_version_id: id} = chain when not is_nil(id) ->
        {:ok, chain, repo().get(ChainVersion, id)}

      existing ->
        do_adopt(existing, key, steps, opts)
    end
  end

  defp do_adopt(existing, key, steps, opts) do
    repo().transaction(fn ->
      chain =
        existing ||
          %Chain{}
          |> Chain.changeset(%{
            key: key,
            name: Keyword.get(opts, :name, key),
            description: Keyword.get(opts, :description)
          })
          |> repo().insert!()

      version =
        %ChainVersion{}
        |> ChainVersion.changeset(%{
          chain_id: chain.id,
          version: next_version(chain.id),
          status: "published",
          steps: pin_steps(steps),
          changelog: Keyword.get(opts, :changelog, "Adopted from code"),
          published_at: DateTime.utc_now()
        })
        |> repo().insert!()

      chain =
        chain
        |> Chain.changeset(%{active_version_id: version.id})
        |> repo().update!()

      {chain, version}
    end)
    |> case do
      {:ok, {chain, version}} -> {:ok, chain, version}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Append a new chain version.

  `steps` may carry an explicit `agent_version`; where it does not, the agent's
  current live version is pinned. Leaving it unpinned is possible — pass
  `follow_live: true` on a step — but is not what a chain does by default.
  """
  @spec create_version(Chain.t(), [map()], keyword()) ::
          {:ok, ChainVersion.t()} | {:error, term()}
  def create_version(%Chain{} = chain, steps, opts \\ []) do
    %ChainVersion{}
    |> ChainVersion.changeset(%{
      chain_id: chain.id,
      version: next_version(chain.id),
      status: Keyword.get(opts, :status, "draft"),
      steps: pin_steps(steps),
      changelog: Keyword.get(opts, :changelog)
    })
    |> repo().insert()
  end

  @doc "Make `version` the chain's live version."
  @spec activate(Chain.t(), ChainVersion.t()) :: {:ok, Chain.t()} | {:error, term()}
  def activate(%Chain{} = chain, %ChainVersion{chain_id: chain_id, id: id})
      when chain_id == chain.id do
    chain
    |> Chain.changeset(%{active_version_id: id})
    |> repo().update()
  end

  def activate(%Chain{}, %ChainVersion{}), do: {:error, :not_this_chain}

  @doc """
  Reorder a chain's steps, producing a new version.

  Reordering is a real change to what the chain does — step 3 reading step 2's
  output is the entire structure — so it versions like any other edit rather than
  being treated as cosmetic.
  """
  @spec reorder(Chain.t(), [String.t()], keyword()) :: {:ok, ChainVersion.t()} | {:error, term()}
  def reorder(%Chain{} = chain, ordered_agent_keys, opts \\ []) do
    case active_version(chain.key) do
      nil ->
        {:error, :no_active_version}

      version ->
        by_key = Map.new(version.steps, &{&1["agent_key"], &1})

        case Enum.reject(ordered_agent_keys, &Map.has_key?(by_key, &1)) do
          [] ->
            steps =
              ordered_agent_keys
              |> Enum.with_index(1)
              |> Enum.map(fn {key, position} -> Map.put(by_key[key], "position", position) end)

            create_version(chain, steps, opts)

          unknown ->
            {:error, {:unknown_steps, unknown}}
        end
    end
  end

  @doc """
  The definition for one step of a chain's live version.

  Resolves the **pinned** agent version rather than the agent's current live one.
  Falls back to the live definition when the pin cannot be found — a pinned
  version that has been deleted should degrade to something runnable rather than
  take the chain down, and the caller's own fallback still sits behind this.
  """
  @spec step_definition(String.t(), String.t()) :: {:ok, Definition.t()} | {:error, term()}
  def step_definition(chain_key, agent_key) do
    with %ChainVersion{} = version <- active_version(chain_key),
         %{} = step <- Enum.find(version.steps, &(&1["agent_key"] == agent_key)) do
      case step["agent_version"] do
        nil -> live_definition(agent_key)
        pinned -> pinned_definition(agent_key, pinned)
      end
    else
      _ -> {:error, :not_found}
    end
  rescue
    # This sits on the agent-construction path, so a database that cannot answer
    # must degrade rather than raise. The caller has its own fallback chain and
    # this returning an error is what lets it run: an unreachable chain should
    # cost you the pin, not the agent.
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  @doc """
  The definition one step of a given version runs: its pin, or live.

  The version rather than the chain, so a run against v3 of a chain resolves
  v3's pins even after v4 was published.
  """
  @spec resolve_step(ChainVersion.t(), map()) :: {:ok, Definition.t()} | {:error, term()}
  def resolve_step(%ChainVersion{}, %{"agent_key" => agent_key} = step) do
    case step["agent_version"] do
      nil -> live_definition(agent_key)
      pinned -> pinned_definition(agent_key, pinned)
    end
  rescue
    error -> {:error, error}
  end

  @doc """
  The definition of a chain's first step — what a chain fixture is an input to.

  Nil when the chain has no live version or its first step cannot be resolved,
  which the caller treats as "nothing to describe" rather than as an error.
  """
  @spec first_step_definition(Chain.t()) :: Definition.t() | nil
  def first_step_definition(%Chain{key: key}) do
    with %ChainVersion{steps: [first | _]} <- active_version(key),
         {:ok, definition} <- step_definition(key, first["agent_key"]) do
      definition
    else
      _ -> nil
    end
  end

  defp pinned_definition(agent_key, pinned) do
    case Definitions.get_version(agent_key, pinned) do
      nil -> live_definition(agent_key)
      version -> Definition.from_map(version.definition)
    end
  end

  defp live_definition(agent_key) do
    case Definitions.active_definition(agent_key) do
      {:ok, definition, _version} -> {:ok, definition}
      other -> other
    end
  end

  # Each step gets the agent's live version number frozen onto it, unless it
  # asked to follow live or already carries a pin.
  defp pin_steps(steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.map(fn {step, position} ->
      step = Map.new(step, fn {k, v} -> {to_string(k), v} end)

      step
      |> Map.put("position", position)
      |> Map.put("agent_version", resolve_pin(step))
      |> Map.delete("follow_live")
    end)
  end

  defp resolve_pin(%{"follow_live" => true}), do: nil
  defp resolve_pin(%{"agent_version" => version}) when is_integer(version), do: version

  defp resolve_pin(%{"agent_key" => agent_key}) do
    case Definitions.get_agent_by_key(agent_key) do
      nil ->
        nil

      agent ->
        case Enum.find(Definitions.versions(agent), &(&1.id == agent.active_version_id)) do
          nil -> nil
          version -> version.version
        end
    end
  end

  defp resolve_pin(_step), do: nil

  defp next_version(chain_id) do
    query = from(v in ChainVersion, where: v.chain_id == ^chain_id, select: max(v.version))
    (repo().one(query) || 0) + 1
  end

  defp repo, do: Config.repo!()
end

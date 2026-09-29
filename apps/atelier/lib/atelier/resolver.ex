defmodule Atelier.Resolver do
  @moduledoc """
  Turns an agent key into the definition that should run right now.

  Sits on the hot path — every agent construction goes through it — so the
  successful case must cost nothing. Resolved definitions live in
  `:persistent_term`, which is free to read and expensive to write, exactly the
  right trade for something read constantly and written when someone publishes.
  Invalidation is a PubSub broadcast, so a publish on one node reaches all of them.

  ## Failing safe, loudly

  Three steps, in order:

    1. the database
    2. the last definition this node successfully resolved
    3. the caller's code-defined baseline

  Each fallback logs at error. An agent that cannot be built takes a conversation
  down with it, and no amount of correctness elsewhere is worth that — but a
  silent fallback is its own failure, because the system would look healthy while
  running a definition nobody chose. So it degrades, and it says so.

  Step 3 is why `resolve/2` takes a `:fallback` function rather than returning an
  error: the host always has a code definition, and the library should use it
  rather than make every call site handle a case that has an obvious answer.

  Internal. The public API is `Atelier`.
  """

  require Logger

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions

  @topic "atelier:versions"

  @doc "The PubSub topic carrying version-activation changes."
  @spec topic() :: String.t()
  def topic, do: @topic

  @doc """
  The definition to build `agent_key` from.

  `:fallback` is a zero-arity function returning the host's code-defined
  `Definition` for this agent. It is called only when both the database and the
  cache have failed to answer. `:composition` names a composition whose live
  version pins the agent version to use — see `resolve_pinned/3`.

  `:version` asks for one published version by number. It is not cached and it
  does not fall back: a caller asking for version 7 wants version 7, and
  quietly handing back a different one would make a pin a suggestion.
  """
  @spec resolve(String.t(), keyword()) :: Definition.t()
  def resolve(agent_key, opts \\ []) when is_binary(agent_key) do
    cond do
      version = Keyword.get(opts, :version) -> resolve_version(agent_key, version)
      key = Keyword.get(opts, :composition) -> resolve_pinned(key, agent_key, opts)
      true -> resolve_live(agent_key, opts)
    end
  end

  # No cache and no fallback. The cache is keyed by agent, so a pinned read
  # would either miss every time or poison the live entry; and the whole point
  # of a pin is that it is this version or an error.
  defp resolve_version(agent_key, version) when is_integer(version) do
    with %{definition: stored} <- Definitions.get_version(agent_key, version),
         {:ok, definition} <- Definition.from_map(stored) do
      definition
    else
      nil ->
        raise "no version #{version} of #{inspect(agent_key)} in this database"

      {:error, reason} ->
        raise "version #{version} of #{inspect(agent_key)} does not parse: #{inspect(reason)}"
    end
  end

  # `composition:` asks for the version the composition's live version pins for
  # this agent, so a node changes when the composition is republished rather
  # than when somebody publishes the node's agent on its own. A composition that
  # has no such node, or no live version, falls through to the agent's own live
  # definition: a composition is an additional layer of intent, not an
  # additional way to fail.
  defp resolve_pinned(composition_key, agent_key, opts) do
    case Atelier.Compositions.node_definition(composition_key, agent_key) do
      %Definition{} = definition -> definition
      _ -> resolve_live(agent_key, opts)
    end
  end

  defp resolve_live(agent_key, opts) do
    case cached(agent_key) do
      {:ok, definition} ->
        definition

      :miss ->
        load(agent_key, opts)
    end
  end

  @doc """
  Resolve without consulting the cache.

  For the parity check and for tests, where reading through a cache would be
  measuring the cache rather than the thing under test.
  """
  @spec resolve_uncached(String.t(), keyword()) :: Definition.t()
  def resolve_uncached(agent_key, opts \\ []) when is_binary(agent_key) do
    load(agent_key, opts)
  end

  defp load(agent_key, opts) do
    case safe_active_definition(agent_key) do
      {:ok, definition} ->
        put_cache(agent_key, definition)
        definition

      {:error, :not_found} ->
        fallback(agent_key, opts, :no_such_agent)

      {:error, reason} ->
        Logger.error("[atelier] resolve failed for #{agent_key}: #{inspect(reason)}")
        stale_or_fallback(agent_key, opts, reason)
    end
  end

  defp stale_or_fallback(agent_key, opts, reason) do
    case last_known(agent_key) do
      {:ok, definition} ->
        Logger.error(
          "[atelier] serving last-known definition for #{agent_key} after #{inspect(reason)}"
        )

        definition

      :miss ->
        fallback(agent_key, opts, reason)
    end
  end

  defp fallback(agent_key, opts, reason) do
    case Keyword.get(opts, :fallback) do
      fun when is_function(fun, 0) ->
        if reason != :no_such_agent do
          Logger.error("[atelier] falling back for #{agent_key} after #{inspect(reason)}")
        end

        fun.()

      _ ->
        raise explain(agent_key, reason)
    end
  end

  # Agents arrive by migration, so "no such agent" on a deployed system almost
  # always means the migrations have not run. Saying that beats a bare
  # not-found, which sends somebody looking at the agent key.
  defp explain(agent_key, :no_such_agent) do
    "no agent #{inspect(agent_key)} in this database — it arrives with the " <>
      "migration that imports agents, so check that migrations have run"
  end

  defp explain(agent_key, reason),
    do: "cannot resolve #{inspect(agent_key)}: #{inspect(reason)}"

  defp safe_active_definition(agent_key) do
    case Definitions.active_definition(agent_key) do
      {:ok, definition, _version} -> {:ok, definition}
      {:error, reason} -> {:error, reason}
    end
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  # ---------------------------------------------------------------------------
  # Cache
  # ---------------------------------------------------------------------------

  @doc "Drop `agent_key` from this node's cache and tell the cluster to do the same."
  @spec invalidate(String.t()) :: :ok
  def invalidate(agent_key) when is_binary(agent_key) do
    invalidate_local(agent_key)
    Phoenix.PubSub.broadcast(Config.pubsub!(), @topic, {:atelier_invalidate, agent_key})
    :ok
  end

  @doc false
  @spec invalidate_local(String.t()) :: :ok
  def invalidate_local(agent_key) do
    :persistent_term.erase(key(agent_key))
    :ok
  end

  @doc "Drop everything this node has cached."
  @spec invalidate_all() :: :ok
  def invalidate_all do
    for {{__MODULE__, _} = k, _} <- :persistent_term.get(), do: :persistent_term.erase(k)
    :ok
  end

  defp cached(agent_key) do
    case :persistent_term.get(key(agent_key), :miss) do
      :miss -> :miss
      definition -> {:ok, definition}
    end
  end

  # The cache doubles as the "last known good" store — a resolved definition is
  # exactly what step 2 of the fallback sequence wants, so there is no second cache.
  defp last_known(agent_key), do: cached(agent_key)

  defp put_cache(agent_key, definition), do: :persistent_term.put(key(agent_key), definition)

  defp key(agent_key), do: {__MODULE__, agent_key}
end

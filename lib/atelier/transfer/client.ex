defmodule Atelier.Transfer.Client do
  @moduledoc """
  The calling half of environment transfer.

  Four operations against a registered peer. Direction is a choice made here, at
  call time, rather than a property of the environment or the key: from wherever
  you are, you can pull from a peer or push to one.

  What you cannot do is publish. `push/3` lands a draft on the far side and
  returns; making it live requires someone logging into that environment and
  taking it through a change request there. There is no remote-publish call, and
  adding one would undo the reason the wire needs no authorization model.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Environments
  alias Atelier.Schema.Environment
  alias Atelier.Transfer
  alias Atelier.Transfer.Landing

  @doc "Ask a peer what format it speaks and what it is."
  @spec describe(Environment.t()) :: {:ok, map()} | {:error, term()}
  def describe(%Environment{} = environment), do: get(environment, "/transfer/describe")

  @doc "What a peer is running: every agent, its live version and content hash."
  @spec list(Environment.t()) :: {:ok, [map()]} | {:error, term()}
  def list(%Environment{} = environment) do
    with {:ok, %{"agents" => agents}} <- get(environment, "/transfer/agents") do
      {:ok, agents}
    end
  end

  @doc """
  What differs between a peer and here.

  Answers "is production running what staging approved" without moving anything —
  drift is worth seeing before it is worth acting on, and a comparison that
  required a transfer would be a comparison nobody makes.
  """
  @spec compare(Environment.t()) :: {:ok, [map()]} | {:error, term()}
  def compare(%Environment{} = environment) do
    with {:ok, remote} <- list(environment) do
      remote_by_key = Map.new(remote, &{&1["agent_key"], &1})
      local_by_key = Map.new(local_agents(), &{&1["agent_key"], &1})
      keys = (Map.keys(remote_by_key) ++ Map.keys(local_by_key)) |> Enum.uniq() |> Enum.sort()

      {:ok,
       Enum.map(keys, fn key ->
         %{
           "agent_key" => key,
           "here" => local_by_key[key],
           "there" => remote_by_key[key],
           "state" => state_of(local_by_key[key], remote_by_key[key])
         }
       end)}
    end
  end

  defp state_of(nil, _there), do: "only_there"
  defp state_of(_here, nil), do: "only_here"

  defp state_of(%{"content_hash" => same}, %{"content_hash" => same}), do: "identical"
  defp state_of(_here, _there), do: "differs"

  @doc """
  Pull one definition from a peer and land it here as a draft.

  `:version` fetches a specific published version rather than whatever is live —
  which is how you pull the exact thing another environment is testing.
  """
  @spec pull(Environment.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def pull(%Environment{} = environment, agent_key, opts \\ []) do
    path = "/transfer/agents/#{URI.encode(agent_key, &URI.char_unreserved?/1)}"
    query = if version = Keyword.get(opts, :version), do: [version: version], else: []

    with {:ok, envelope} <- get(environment, path, params: query),
         {:ok, definition, provenance} <- Transfer.open(envelope) do
      Landing.land(definition, Map.put(provenance, :environment, environment.name),
        direction: "pull",
        environment_id: environment.id,
        actor_id: Keyword.get(opts, :actor_id)
      )
    end
  end

  @doc """
  Push a local definition to a peer, where it lands as a draft.

  Refused for a peer marked read-only. That flag is how an environment stays
  pullable-from without being litterable-with — useful for production, where
  everyone benefits from reading what it runs and nobody needs to leave drafts.
  """
  @spec push(Environment.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def push(environment, agent_key, opts \\ [])

  def push(%Environment{read_only: true}, _agent_key, _opts), do: {:error, :read_only_peer}

  def push(%Environment{} = environment, agent_key, opts) do
    with {:ok, definition, version} <- local_definition(agent_key, Keyword.get(opts, :version)) do
      envelope =
        Transfer.envelope(definition,
          version: version.version,
          environment: Application.get_env(:atelier, :environment_label, "unknown"),
          exported_at: DateTime.utc_now()
        )

      post(
        environment,
        "/transfer/agents/#{URI.encode(agent_key, &URI.char_unreserved?/1)}",
        envelope
      )
    end
  end

  defp local_definition(agent_key, nil) do
    case Definitions.active_definition(agent_key) do
      {:ok, definition, version} -> {:ok, definition, version}
      _ -> {:error, :not_found}
    end
  end

  defp local_definition(agent_key, number) do
    case Definitions.get_version(agent_key, number) do
      nil ->
        {:error, :not_found}

      version ->
        with {:ok, definition} <- Definition.from_map(version.definition),
             do: {:ok, definition, version}
    end
  end

  defp local_agents do
    for agent <- Definitions.list_agents(),
        {:ok, _definition, version} <- [Definitions.active_definition(agent.key)] do
      %{
        "agent_key" => agent.key,
        "version" => version.version,
        "content_hash" => version.content_hash
      }
    end
  end

  defp get(environment, path, opts \\ []) do
    request(environment, :get, path, Keyword.get(opts, :params, []), nil)
  end

  defp post(environment, path, body), do: request(environment, :post, path, [], body)

  defp request(environment, method, path, params, body) do
    case Environments.api_key(environment) do
      nil ->
        {:error, :no_api_key}

      key ->
        [
          method: method,
          url: environment.base_url <> path,
          params: params,
          headers: [{"authorization", "Bearer " <> key}],
          json: body,
          receive_timeout: 15_000,
          retry: false
        ]
        |> Keyword.reject(fn {_k, v} -> is_nil(v) end)
        # A host may need to add a proxy, a CA bundle, or a longer timeout, and a
        # test needs to point the client at a stub. One seam serves all three.
        |> Keyword.merge(Application.get_env(:atelier, :req_options, []))
        |> Req.request()
        |> handle_response()
    end
  end

  defp handle_response({:ok, %{status: status, body: body}}) when status in 200..299,
    do: {:ok, body}

  defp handle_response({:ok, %{status: 401}}), do: {:error, :unauthorized}
  defp handle_response({:ok, %{status: 404}}), do: {:error, :not_found}
  defp handle_response({:ok, %{status: status, body: body}}), do: {:error, {:http, status, body}}
  defp handle_response({:error, reason}), do: {:error, {:transport, reason}}
end

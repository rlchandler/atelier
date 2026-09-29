defmodule Atelier.Tools do
  @moduledoc """
  The tool catalog: contracts, their versions, and whether anything implements them.

  Two rules run through everything here.

  **Contracts are data; implementations are code.** The builder authors and
  versions the first and only ever *checks* the second (§ `Tools.Registry`).

  **A contract with no implementation may be drafted but never published.** This
  is the contract ↔ implementation drift check, and it is the single most likely
  regression in the migration away from a build-time bundle: it used to run in
  CI, it now runs at the approval gate, and losing it silently would mean an
  agent that calls a tool which does not exist — discovered in production, by a
  user.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Schema.ToolContract
  alias Atelier.Tools.Fulfilment

  @doc "Every current contract, by name."
  @spec list() :: [ToolContract.t()]
  def list do
    repo().all(
      from(c in ToolContract,
        where: c.status != "retired",
        distinct: c.name,
        order_by: [asc: c.name, desc: c.version]
      )
    )
  end

  @doc "The newest version of one contract, or nil."
  @spec get(String.t()) :: ToolContract.t() | nil
  def get(name) when is_binary(name) do
    repo().one(
      from(c in ToolContract,
        where: c.name == ^name,
        order_by: [desc: c.version],
        limit: 1
      )
    )
  end

  @doc "Every version of one contract, newest first."
  @spec versions(String.t()) :: [ToolContract.t()]
  def versions(name) when is_binary(name) do
    repo().all(from(c in ToolContract, where: c.name == ^name, order_by: [desc: c.version]))
  end

  @doc """
  Author a contract, or a new version of one.

  Append-only, like every other version in this library: editing a contract
  writes version N+1 rather than mutating N, because an agent version that
  referenced the old shape is entitled to still mean what it meant.

  Authoring, so it needs `:draft`: a contract is what the publish gate checks a
  definition's tools against, so writing one changes what may ship.
  """
  @spec upsert(map(), Actor.t()) ::
          {:ok, ToolContract.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def upsert(attrs, %Actor{} = actor) do
    if Actor.can?(actor, :draft), do: do_upsert(attrs), else: {:error, :forbidden}
  end

  defp do_upsert(attrs) do
    name = attrs[:name] || attrs["name"]

    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("version", next_version(name))

    changeset = ToolContract.changeset(%ToolContract{}, attrs)

    # Status is decided from the version being written, not the one already
    # stored. Asking the stored row would mean a contract edited *into*
    # fulfilment still recorded itself as unfulfilled — right about the past and
    # wrong about the row it is writing.
    changeset
    |> Ecto.Changeset.put_change(
      :status,
      status_for(name, Ecto.Changeset.apply_changes(changeset))
    )
    |> repo().insert()
  end

  @doc """
  Re-check every contract against the registry and record what changed.

  Implementations arrive by deploy, not by anything the builder does, so a
  contract that was `awaiting_implementation` yesterday may be `ready` today with
  no row having been touched. This reconciles that.
  """
  @spec reconcile() :: %{ready: [String.t()], awaiting: [String.t()]}
  def reconcile do
    for contract <- list(), reduce: %{ready: [], awaiting: []} do
      acc ->
        status = status_for(contract.name)

        if status != contract.status do
          contract
          |> Ecto.Changeset.change(status: status)
          |> repo().update!()
        end

        case status do
          "ready" -> %{acc | ready: [contract.name | acc.ready]}
          _ -> %{acc | awaiting: [contract.name | acc.awaiting]}
        end
    end
  end

  @doc "Whether an implementation for `name` resolves on this node."
  @spec implemented?(String.t()) :: boolean()
  def implemented?(name), do: registry().implemented?(name)

  @doc "The implementing module for `name`, or nil."
  @spec implementation(String.t()) :: module() | nil
  def implementation(name), do: registry().implementation(name)

  @doc "Every tool name this node has code for."
  @spec implementations() :: [String.t()]
  def implementations, do: registry().implementations()

  @doc """
  Run a tool for real.

  The one call in this library that makes something happen, and it is a
  delegation: the host owns behaviour, and this asks. Callers are expected to
  have checked `invocable?/1` first — that check is about whether a tool *may*
  ever be run, and it is not this function's job to second-guess a caller that
  already made that decision.
  """
  @spec invoke(String.t(), map(), map()) :: {:ok, term()} | {:error, term()}
  def invoke(name, args, context), do: registry().invoke(name, args, context)

  @doc """
  The tools named by `definition` that nothing implements here.

  This is the check the publish gate runs. Empty means publishable; anything else
  is the list of promises the definition makes that this deployment cannot keep.
  """
  @spec unimplemented([String.t()]) :: [String.t()]
  def unimplemented(tool_names) when is_list(tool_names) do
    Enum.reject(tool_names, &implemented?/1)
  end

  @doc """
  Whether the code behind `contract` does what it promises.

  See `Atelier.Tools.Fulfilment`. A registry that does not implement
  `declaration/1` leaves every contract unfulfilled, which is loud and correct:
  the check has not been done.
  """
  @spec fulfilment(ToolContract.t()) :: :ok | {:error, [String.t()]}
  def fulfilment(%ToolContract{} = contract) do
    Fulfilment.check(contract, declaration(contract.name))
  end

  @doc """
  Tools among `tool_names` that may never be executed from here.

  A tool is invocable when it is declared side-effect-free or declares how it can
  be run safely. Anything else is refused — the absence of a declaration reads as
  a refusal rather than as permission, which is the only safe default when the
  tool might be `run_opentofu`.
  """
  @spec not_invocable([String.t()]) :: [String.t()]
  def not_invocable(tool_names) when is_list(tool_names) do
    tool_names
    |> Enum.map(&{&1, get(&1)})
    |> Enum.reject(fn {_name, contract} -> contract && invocable?(contract) end)
    |> Enum.map(fn {name, _contract} -> name end)
    |> Enum.sort()
  end

  @doc "Contracts among `tool_names` whose implementation does not fulfil them."
  @spec unfulfilled([String.t()]) :: [String.t()]
  def unfulfilled(tool_names) when is_list(tool_names) do
    tool_names
    |> Enum.filter(&implemented?/1)
    |> Enum.filter(fn name ->
      case get(name) do
        nil -> false
        contract -> fulfilment(contract) != :ok
      end
    end)
    |> Enum.sort()
  end

  @doc "What the implementation of `name` declares it fulfils, or nil."
  @spec declaration(String.t()) :: map() | nil
  def declaration(name) do
    registry = registry()

    if Config.exports?(registry, :declaration, 1) do
      registry.declaration(name)
    else
      nil
    end
  end

  @doc """
  Whether a tool may be invoked for real in a tool experiment.

  Side-effect-free tools may. Anything else may only if it has declared how it
  can be run safely — a scratch workspace, a dry-run flag. A tool with no
  declared sandbox is never invoked, which is why the absence of one reads as a
  refusal rather than as permission.
  """
  @spec invocable?(ToolContract.t()) :: boolean()
  def invocable?(%ToolContract{side_effect_free: true}), do: true

  def invocable?(%ToolContract{sandbox_mode: mode}) when is_map(mode) and map_size(mode) > 0,
    do: true

  def invocable?(%ToolContract{}), do: false

  @doc "Contracts an MCP client can list. Retired and unimplemented ones are omitted."
  @spec mcp_tools() :: [map()]
  def mcp_tools do
    list()
    |> Enum.filter(&(&1.status == "ready"))
    |> Enum.map(&ToolContract.to_mcp/1)
  end

  defp next_version(nil), do: 1

  defp next_version(name) do
    case repo().one(from(c in ToolContract, where: c.name == ^name, select: max(c.version))) do
      nil -> 1
      version -> version + 1
    end
  end

  defp status_for(nil), do: "awaiting_implementation"
  # Three states, not two. "A module exists" was never the question worth
  # answering — a tool implemented differently from its contract is worse than an
  # unimplemented one, because nothing about the catalog looks wrong.
  defp status_for(name) do
    case get(name) do
      nil -> if implemented?(name), do: "ready", else: "awaiting_implementation"
      contract -> status_for(name, contract)
    end
  end

  defp status_for(name, contract) do
    cond do
      not implemented?(name) -> "awaiting_implementation"
      fulfilment(contract) == :ok -> "ready"
      true -> "contract_unfulfilled"
    end
  end

  defp registry, do: Config.tool_registry()
  defp repo, do: Config.repo!()
end

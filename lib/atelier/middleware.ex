defmodule Atelier.Middleware do
  @moduledoc """
  The middleware an agent runs, as data.

  Middleware is where an agent's behaviour actually changes: it rewrites the
  message list when it grows too long, appends to the system prompt, records what
  happened, extracts a structured field. A definition that describes the prompt
  and the tools and says nothing about the middleware describes about half an
  agent.

  It takes the same shape as tools, deliberately, because it is the same problem:
  the *contract* is data somebody edits and reviews, and the *implementation* is
  code that stays in the host. One pattern to learn rather than two.

  ## Order is not incidental

  `before_model` hooks run in order and `after_model` hooks run in **reverse**,
  so the list is a sequence rather than a set. Observability goes first precisely
  so that it sees state before anything mutates it and sees the final state on
  the way out.

  ## Locked entries

  A contract may be `locked`, meaning a published definition cannot omit it. That
  is not paternalism about style — a definition that excludes the observability
  middleware has removed the audit trail from the audit tool, permanently and
  invisibly.

  Per-run overrides are a different thing and are not bound by this: turning
  something off to isolate a behaviour in your own experiment is your business,
  it lasts one run, and it is recorded on the run.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Schema.MiddlewareContract

  import Ecto.Query, only: [from: 2]

  @doc "Every contract, newest version of each, retired ones omitted."
  @spec list() :: [MiddlewareContract.t()]
  def list do
    repo().all(
      from(c in MiddlewareContract,
        where: c.status != "retired",
        distinct: c.name,
        order_by: [asc: c.name, desc: c.version]
      )
    )
  end

  @doc "The newest version of one contract, or nil."
  @spec get(String.t()) :: MiddlewareContract.t() | nil
  def get(name) when is_binary(name) do
    repo().one(
      from(c in MiddlewareContract, where: c.name == ^name, order_by: [desc: c.version], limit: 1)
    )
  end

  @doc "Every version of one contract, newest first."
  @spec versions(String.t()) :: [MiddlewareContract.t()]
  def versions(name) when is_binary(name) do
    repo().all(from(c in MiddlewareContract, where: c.name == ^name, order_by: [desc: c.version]))
  end

  @doc """
  Write a new version of a contract.

  Append-only, like everything else here: a definition that named the old shape
  is entitled to still mean what it meant.
  """
  @spec upsert(map()) :: {:ok, MiddlewareContract.t()} | {:error, Ecto.Changeset.t()}
  def upsert(attrs) do
    name = attrs[:name] || attrs["name"]

    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("version", next_version(name))
      |> Map.put("status", status_for(name))

    %MiddlewareContract{}
    |> MiddlewareContract.changeset(attrs)
    |> repo().insert()
  end

  @doc "Whether an implementation for `name` resolves on this node."
  @spec implemented?(String.t()) :: boolean()
  def implemented?(name) do
    case registry() do
      nil -> false
      registry -> registry.implemented?(name)
    end
  end

  @doc "The implementing module for `name`, or nil."
  @spec implementation(String.t()) :: module() | nil
  def implementation(name) do
    case registry() do
      nil -> nil
      registry -> registry.implementation(name)
    end
  end

  @doc "Middleware named by a definition that nothing implements here."
  @spec unimplemented([map()]) :: [String.t()]
  def unimplemented(entries) do
    entries
    |> names()
    |> Enum.reject(&implemented?/1)
    |> Enum.sort()
  end

  @doc """
  Locked contracts a definition leaves out.

  Empty is the only publishable answer. A published definition that omits a
  locked middleware is the failure this exists to prevent.
  """
  @spec missing_locked([map()]) :: [String.t()]
  def missing_locked(entries) do
    named = names(entries)

    list()
    |> Enum.filter(& &1.locked)
    |> Enum.map(& &1.name)
    |> Enum.reject(&(&1 in named))
    |> Enum.sort()
  end

  @doc """
  The names a definition's middleware list refers to.

  Tolerates the older shape, `%{"module" => "Sagents.Middleware.Summarization"}`,
  which is what definitions adopted before contracts existed still carry. The
  last segment of the module is the name, which is exactly how the contracts are
  seeded from them.
  """
  @spec names([map()]) :: [String.t()]
  def names(entries) do
    entries
    |> List.wrap()
    |> Enum.map(&name_of/1)
    |> Enum.reject(&is_nil/1)
  end

  defp name_of(%{"name" => name}) when is_binary(name), do: name
  defp name_of(%{name: name}) when is_binary(name), do: name

  defp name_of(%{"module" => module}) when is_binary(module),
    do: module |> String.split(".") |> List.last()

  defp name_of(_entry), do: nil

  defp next_version(nil), do: 1

  defp next_version(name) do
    case get(name) do
      nil -> 1
      contract -> contract.version + 1
    end
  end

  defp status_for(name) do
    if implemented?(name), do: "ready", else: "awaiting_implementation"
  end

  defp registry, do: Config.middleware_registry()
  defp repo, do: Config.repo!()
end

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

  ## Nothing here is mandatory

  A contract could once be *locked*, meaning a published definition could not
  omit it, and it existed for one entry: the capture middleware. The runtime
  adds that to every agent it builds now (`Atelier.Runtime.Sagents`), so a
  definition cannot leave it out and there is nothing for a gate to protect.
  What a definition names is what it chose.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Schema.MiddlewareContract

  import Ecto.Query, only: [from: 2]

  @doc "Every contract, newest version of each, retired ones omitted."
  @spec list() :: [MiddlewareContract.t()]
  def list do
    # The newest non-retired version of each name, by joining to the highest
    # version per name — what `DISTINCT ON` says on Postgres, written so SQLite
    # can run it too.
    newest =
      from(c in MiddlewareContract,
        where: c.status != "retired",
        group_by: c.name,
        select: %{name: c.name, version: max(c.version)}
      )

    repo().all(
      from(c in MiddlewareContract,
        join: n in subquery(newest),
        on: c.name == n.name and c.version == n.version,
        order_by: [asc: c.name]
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

  # The run-time half — what is implemented here, and the names a definition
  # refers to — lives with the code that runs agents.
  alias Atelier.Middleware.Implementations

  defdelegate implemented?(name), to: Implementations
  defdelegate implementation(name), to: Implementations
  defdelegate unimplemented(entries), to: Implementations
  defdelegate names(entries), to: Implementations

  @doc """
  Write a contract for every registered middleware that has none, so a fresh
  database has the catalog its registry implies. It never overwrites: a
  contract somebody edited in the builder is theirs.

  Idempotent, never overwriting. Returns what happened to each name.
  """
  @spec seed() :: [{String.t(), :seeded | :present | {:error, term()}}]
  def seed do
    for {name, entry} <- Atelier.Middleware.Modules.entries() |> Enum.sort_by(&elem(&1, 0)) do
      case get(name) do
        nil -> {name, insert(name, entry)}
        _existing -> {name, :present}
      end
    end
  end

  defp insert(name, entry) do
    attrs = %{
      name: name,
      description: entry.description,
      options: entry.options,
      mutates_state: entry.mutates_state,
      changelog: "Seeded from the registry"
    }

    case upsert(attrs) do
      {:ok, _contract} -> :seeded
      {:error, changeset} -> {:error, changeset}
    end
  end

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

  defp repo, do: Config.repo!()
end

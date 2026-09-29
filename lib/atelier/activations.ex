defmodule Atelier.Activations do
  @moduledoc """
  What is live, for whom.

  An activation is a record, not a setting. Rolling back writes a new one rather
  than editing or deleting the old — "we ran v7 for three hours and went back" is
  a fact about the system, and tidying it away loses the only account of what
  happened.

  ## Percentage

  A version can be published and route to nobody. That is not a degenerate case;
  it is how a publish mechanism gets watched before it carries traffic. Assignment
  is stable per correlation key, so a conversation does not flip versions between
  turns — a rollout that reassigns on every request is not a rollout, it is a
  coin toss per turn.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Config
  alias Atelier.Schema.Activation

  @doc "Live activations for an agent, most specific scope first."
  @spec active(String.t()) :: [Activation.t()]
  def active(agent_id) do
    repo().all(
      from(a in Activation,
        where: a.agent_id == ^agent_id and is_nil(a.deactivated_at),
        order_by: [desc: a.activated_at]
      )
    )
  end

  @doc "Every activation ever, newest first — the history of what ran when."
  @spec history(String.t()) :: [Activation.t()]
  def history(agent_id) do
    repo().all(
      from(a in Activation, where: a.agent_id == ^agent_id, order_by: [desc: a.activated_at])
    )
  end

  @doc """
  Make a version live, retiring whatever it replaces at the same scope.

  Retiring only the *same scope* matters: activating a version for one account
  must not silently switch everybody else back.
  """
  @spec activate(String.t(), String.t(), keyword()) :: {:ok, Activation.t()} | {:error, term()}
  def activate(agent_id, version_id, opts \\ []) do
    scope = Keyword.get(opts, :scope, "global")
    scope_id = Keyword.get(opts, :scope_id)

    repo().transaction(fn ->
      deactivate_scope(agent_id, scope, scope_id)

      %Activation{}
      |> Activation.changeset(%{
        agent_id: agent_id,
        version_id: version_id,
        scope: scope,
        scope_id: scope_id,
        percentage: Keyword.get(opts, :percentage, 100),
        activated_at: DateTime.utc_now(),
        activated_by: Keyword.get(opts, :actor_id),
        reason: Keyword.get(opts, :reason)
      })
      |> repo().insert()
      |> case do
        {:ok, activation} -> activation
        {:error, changeset} -> repo().rollback(changeset)
      end
    end)
  end

  defp deactivate_scope(agent_id, scope, scope_id) do
    query =
      from(a in Activation,
        where: a.agent_id == ^agent_id and a.scope == ^scope and is_nil(a.deactivated_at)
      )

    query =
      case scope_id do
        nil -> from(a in query, where: is_nil(a.scope_id))
        id -> from(a in query, where: a.scope_id == ^id)
      end

    repo().update_all(query, set: [deactivated_at: DateTime.utc_now()])
  end

  @doc """
  Which version applies for `correlation`, or nil for "the agent's default".

  Most specific scope wins, and a percentage is honoured with a **stable**
  assignment: the same correlation key always lands on the same side of the
  split, so a conversation does not change versions between turns.
  """
  @spec resolve(String.t(), map()) :: String.t() | nil
  def resolve(agent_id, correlation \\ %{}) do
    agent_id
    |> active()
    |> Enum.sort_by(&scope_rank(&1.scope))
    |> Enum.find_value(fn activation ->
      if applies?(activation, correlation) and rolled_in?(activation, correlation),
        do: activation.version_id
    end)
  end

  # Specific before general, so an account pin beats a global rollout.
  defp scope_rank("account"), do: 0
  defp scope_rank("project"), do: 1
  defp scope_rank("kind"), do: 2
  defp scope_rank("environment"), do: 3
  defp scope_rank("global"), do: 4
  defp scope_rank(_other), do: 5

  defp applies?(%Activation{scope: "global"}, _correlation), do: true

  defp applies?(%Activation{scope: scope, scope_id: scope_id}, correlation) do
    to_string(Map.get(correlation, scope) || Map.get(correlation, String.to_existing_atom(scope))) ==
      scope_id
  rescue
    ArgumentError -> false
  end

  defp rolled_in?(%Activation{percentage: 100}, _correlation), do: true
  defp rolled_in?(%Activation{percentage: 0}, _correlation), do: false

  defp rolled_in?(%Activation{percentage: percentage} = activation, correlation) do
    bucket(activation, correlation) < percentage
  end

  # Hashed on the activation id plus the correlation key, so the same
  # conversation stays on the same side for the life of the activation — and a
  # later activation reshuffles deliberately rather than inheriting the old split.
  defp bucket(activation, correlation) do
    key = correlation_key(correlation) || activation.id

    :sha256
    |> :crypto.hash(activation.id <> "|" <> to_string(key))
    |> :binary.decode_unsigned()
    |> rem(100)
  end

  defp correlation_key(correlation) do
    Map.get(correlation, "conversation_id") || Map.get(correlation, :conversation_id) ||
      Map.get(correlation, "account_id") || Map.get(correlation, :account_id)
  end

  defp repo, do: Config.repo!()
end

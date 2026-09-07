defmodule Atelier.Migrations.V19 do
  @moduledoc """
  A change request may propose a chain.

  Until now a request always moved an agent from its live version to a
  candidate. A chain's arrangement — which agents, in what order, with what
  hand-offs — is production behaviour of the same weight, and it reached
  production by a click that published at once. It now takes the same path:
  a draft, a request, somebody else's approval. `subject` says which kind of
  thing a request is about, `chain_id` names the chain, and `agent_id` may be
  empty for the first time.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:atelier_change_requests, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:chain_id, :binary_id)
      modify(:agent_id, :binary_id, null: true)
    end

    create(index(:atelier_change_requests, [:chain_id, :status], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    table_name =
      if prefix, do: "#{prefix}.atelier_change_requests", else: "atelier_change_requests"

    execute("DELETE FROM #{table_name} WHERE agent_id IS NULL")

    drop(index(:atelier_change_requests, [:chain_id, :status], prefix: prefix))

    alter table(:atelier_change_requests, prefix: prefix) do
      modify(:agent_id, :binary_id, null: false)
      remove(:chain_id)
      remove(:subject)
    end
  end
end

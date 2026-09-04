defmodule Atelier.Migrations.V11 do
  @moduledoc """
  Names for the people whose ids appear all over this schema.

  Drafts, change requests, approvals, publishes, and activations all record *who*
  as an opaque id, because that is the only identifier a library can be sure a
  host has. It makes for an audit trail nobody can read: "Held by
  d5ed229e-a61c-4fa8-80f9-261062691e2a" is technically complete and practically
  useless.

  One table rather than a `_name` column on each of five, because the id is
  already recorded everywhere and this makes every existing row displayable
  without touching any of them — including rows written before this table
  existed, once that person acts again.

  It stores the **latest known** label rather than the one current at the time of
  the action. For an audit trail there is an argument for freezing it, and it
  loses to the ordinary case: people change email addresses far less often than
  they read audit trails, and "who is this" is better answered by a current name
  than a stale one.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_actors, primary_key: false, prefix: prefix) do
      # The host's own identifier, whatever shape it takes.
      add(:id, :string, primary_key: true)
      add(:label, :string)
      add(:last_seen_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end
  end

  @doc false
  def down(opts \\ []) do
    drop(table(:agent_builder_actors, prefix: Keyword.get(opts, :prefix)))
  end
end

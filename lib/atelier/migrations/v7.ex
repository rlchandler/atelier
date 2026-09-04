defmodule Atelier.Migrations.V7 do
  @moduledoc """
  Registered environments, and an audit of everything moved between them.

  A definition can be pushed or pulled in either direction — laptop to prod, prod
  to laptop, staging to prod. That is safe for exactly one reason: **a transfer
  can only ever create a draft.** It cannot publish, activate, or overwrite. The
  gate is not the wire; it is the publish.

  So the worst a leaked key does is read definitions and litter drafts — noise,
  reviewable and deletable, not a takeover.

  Transfers are audited on both ends and in both directions, because "who moved
  this here" is the first question anyone asks about a definition they did not
  write.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_environments, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(:name, :string, null: false)
      add(:label, :string)
      add(:base_url, :string, null: false)

      # Encrypted at rest and never displayed after entry. A key that can be read
      # back out of a settings page is a key that ends up in a screenshot.
      add(:api_key_encrypted, :binary)

      # A peer we may pull from but not push to. Useful for production: everyone
      # can read what it runs, nobody can litter it with drafts.
      add(:read_only, :boolean, null: false, default: false)

      add(:format_version, :integer)
      add(:last_seen_at, :utc_datetime_usec)
      add(:active, :boolean, null: false, default: true)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_environments, [:name], prefix: prefix))

    create table(:agent_builder_environment_transfers, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      # Null for an inbound transfer from a peer we have not registered — we
      # still record that it happened, because "an unregistered key pushed this"
      # is exactly the entry worth having.
      add(:environment_id, :binary_id)
      add(:environment_name, :string)

      add(:direction, :string, null: false)
      add(:agent_key, :string)
      add(:source_version, :integer)
      add(:content_hash, :string)
      add(:landed_version_id, :binary_id)

      add(:actor_id, :string)
      add(:outcome, :string, null: false)
      add(:detail, :text)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(index(:agent_builder_environment_transfers, [:inserted_at], prefix: prefix))
    create(index(:agent_builder_environment_transfers, [:agent_key], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_environment_transfers, prefix: prefix))
    drop(table(:agent_builder_environments, prefix: prefix))
  end
end

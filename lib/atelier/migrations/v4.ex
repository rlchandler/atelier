defmodule Atelier.Migrations.V4 do
  @moduledoc """
  Chains: ordered pipelines of agents, versioned as one thing.

  A chain version stores its steps **with the agent version each one pinned to**.
  That is the whole point of versioning a chain as a unit: if steps floated to
  whatever their agents happen to be running, "which combination did we ship" —
  the question you ask after a bad run — would have no answer.

  It is a deliberate asymmetry with sub-agents, which follow live by default. A
  chain is a pipeline authored and shipped as a whole; a sub-agent is a shared
  component invoked at the model's discretion, and pinning every caller to a
  version would mean a shared fix either never ships or ships inconsistently.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_chains, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(:key, :string, null: false)
      add(:name, :string)
      add(:description, :text)
      add(:active_version_id, :binary_id)
      add(:draft_version_id, :binary_id)
      add(:archived_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_chains, [:key], prefix: prefix))

    create table(:agent_builder_chain_versions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :chain_id,
        references(:agent_builder_chains,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:version, :integer, null: false)
      add(:status, :string, null: false, default: "draft")

      # Ordered: [{position, name, agent_key, agent_version}]. The pin is the
      # agent_version; a null there means "follow live", which is available but
      # is not what a chain does by default.
      add(:steps, {:array, :map}, null: false, default: [])

      add(:content_hash, :string, null: false)
      add(:changelog, :text)
      add(:published_at, :utc_datetime_usec)
      add(:published_by, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_chain_versions, [:chain_id, :version], prefix: prefix))
    create(index(:agent_builder_chain_versions, [:content_hash], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_chain_versions, prefix: prefix))
    drop(table(:agent_builder_chains, prefix: prefix))
  end
end

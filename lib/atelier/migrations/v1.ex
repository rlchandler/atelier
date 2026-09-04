defmodule Atelier.Migrations.V1 do
  @moduledoc """
  Agents and their immutable versions.

  Two tables, and one constraint worth reading twice: `agent_builder_agents`
  points at its active and draft versions, but those columns carry **no foreign
  key**. A version row is never deleted, so the reference cannot dangle, and
  keeping the constraint off avoids a circular dependency between two tables that
  each want to reference the other.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_agents, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      # The host's own identifier for this agent — whatever it hands the
      # resolver. Unique, because it is how everything addresses the agent.
      add(:key, :string, null: false)
      add(:name, :string)
      add(:description, :text)
      add(:construction_path, :string)

      # No FK: see the moduledoc.
      add(:active_version_id, :binary_id)
      add(:draft_version_id, :binary_id)
      add(:archived_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_agents, [:key], prefix: prefix))

    create table(:agent_builder_agent_versions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:agent_builder_agents,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:version, :integer, null: false)
      add(:status, :string, null: false, default: "draft")

      # The whole self-contained definition, and the digest that identifies it.
      add(:definition, :map, null: false, default: %{})
      add(:content_hash, :string, null: false)
      add(:format_version, :integer)

      add(:changelog, :text)
      add(:parent_version_id, :binary_id)

      # Where this definition came from. `transferred` fills the source_* columns.
      add(:origin, :string, null: false, default: "authored")
      add(:source_environment, :string)
      add(:source_version, :integer)
      add(:source_hash, :string)
      add(:transferred_at, :utc_datetime_usec)

      add(:published_at, :utc_datetime_usec)
      add(:published_by, :string)
      add(:approved_by, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_agent_versions, [:agent_id, :version], prefix: prefix))
    create(index(:agent_builder_agent_versions, [:agent_id, :status], prefix: prefix))

    # Drift comparison between environments is a hash lookup, so it gets an index.
    create(index(:agent_builder_agent_versions, [:content_hash], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_agent_versions, prefix: prefix))
    drop(table(:agent_builder_agents, prefix: prefix))
  end
end

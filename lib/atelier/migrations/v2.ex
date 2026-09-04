defmodule Atelier.Migrations.V2 do
  @moduledoc """
  Fixtures and runs — the iteration loop's storage.

  A **fixture** is a test input: the messages to send, the context variable
  values to fill, and any tool results to stub. Named and reusable, so a version
  can be run against the same input every time rather than against whatever
  somebody typed that afternoon.

  A **run** is one execution of one definition against one input, and the table
  is append-only. Editing a completed run forks a child; re-running an unchanged
  one appends a sibling. That is not bookkeeping for its own sake — a single
  sample of a stochastic system is an anecdote, and the branches that were tried
  and rejected are often the most useful part of the record.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    # Who is holding the draft. On the agent rather than the version, because
    # the question is "may I start editing", which is asked before a draft
    # version exists.
    alter table(:agent_builder_agents, prefix: prefix) do
      add(:draft_held_by, :string)
      add(:draft_held_at, :utc_datetime_usec)
    end

    create table(:agent_builder_fixtures, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      # Nullable: a fixture written against a blank prompt belongs to no agent
      # yet, and forcing one would mean inventing an agent to hold it.
      add(
        :agent_id,
        references(:agent_builder_agents,
          type: :binary_id,
          on_delete: :nilify_all,
          prefix: prefix
        )
      )

      add(:name, :string, null: false)
      add(:description, :text)
      add(:input, :map, null: false, default: %{})

      # Where it came from. A fixture seeded from production carries production
      # data and inherits its retention obligations, so provenance is recorded
      # rather than inferred.
      add(:source, :string, null: false, default: "manual")
      add(:source_ref, :map, null: false, default: %{})

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:agent_builder_fixtures, [:agent_id], prefix: prefix))
    create(unique_index(:agent_builder_fixtures, [:agent_id, :name], prefix: prefix))

    create table(:agent_builder_runs, primary_key: false, prefix: prefix) do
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

      # The definition that was run, frozen on the row. A run has to stay
      # readable after the version it came from is superseded.
      add(:version_id, :binary_id)
      add(:definition_hash, :string)

      add(
        :fixture_id,
        references(:agent_builder_fixtures,
          type: :binary_id,
          on_delete: :nilify_all,
          prefix: prefix
        )
      )

      add(:seq, :integer, null: false)
      add(:label, :string)
      add(:parent_run_id, :binary_id)

      add(:request, :map, null: false, default: %{})
      add(:response, :map)

      add(:status, :string, null: false, default: "pending")
      add(:error, :text)
      add(:latency_ms, :integer)
      add(:token_usage, :map, null: false, default: %{})
      add(:estimated_cost, :float)

      add(:rating, :integer)
      add(:notes, :text)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_runs, [:agent_id, :seq], prefix: prefix))
    create(index(:agent_builder_runs, [:agent_id, :inserted_at], prefix: prefix))
    create(index(:agent_builder_runs, [:fixture_id], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_runs, prefix: prefix))
    drop(table(:agent_builder_fixtures, prefix: prefix))

    alter table(:agent_builder_agents, prefix: prefix) do
      remove(:draft_held_by)
      remove(:draft_held_at)
    end
  end
end

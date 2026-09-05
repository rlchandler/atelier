defmodule Atelier.Migrations.V16 do
  @moduledoc """
  Traces become the library's tables.

  `atelier_traces` is one agent session — everything a single agent did from
  construction to its last model turn — and `atelier_events` its captured
  moments in Collector order. The correlation columns are **generated from
  the host's declaration** (`Atelier.Correlation`): one typed column and,
  where asked, one index per declared field. That is what the declaration was
  written for, and it is why a host that adds a field later needs a migration
  of its own (`Atelier.Migration.correlation_diff/0` says which).

  No foreign keys from a trace to anything, deliberately: a trace is evidence
  and has to outlive what it describes.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  alias Atelier.Correlation

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:atelier_traces, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      # Who ran: the runtime identity, the builder's agent key and version when
      # the agent was built from a definition, and the host's kind label.
      add(:agent_id, :string, null: false)
      add(:agent_key, :string)
      add(:agent_version_id, :binary_id)
      add(:kind, :string, null: false)

      add(:model, :string)
      add(:provider, :string)
      add(:status, :string, null: false, default: "running")
      add(:started_at, :utc_datetime_usec)
      add(:ended_at, :utc_datetime_usec)

      # Rollups, so the index never reads the events table.
      add(:event_count, :integer, null: false, default: 0)
      add(:tool_call_count, :integer, null: false, default: 0)
      add(:interaction_count, :integer, null: false, default: 0)
      add(:dropped_count, :integer, null: false, default: 0)
      add(:token_usage, :map, null: false, default: %{})
      add(:error, :text)
      add(:final_state, :map)

      # Delegation: a sub-agent's trace, and the trace that delegated to it.
      add(:delegated, :boolean, null: false, default: false)
      add(:parent_trace_id, :binary_id)
      add(:delegation_call_id, :string)

      for field <- Correlation.fields() do
        add(field.name, field.column_type)
      end

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_traces, [:agent_key, :inserted_at], prefix: prefix))
    create(index(:atelier_traces, [:kind], prefix: prefix))
    create(index(:atelier_traces, [:inserted_at], prefix: prefix))

    create(
      index(:atelier_traces, [:parent_trace_id],
        where: "parent_trace_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(index(:atelier_traces, [:delegated], where: "delegated = true", prefix: prefix))

    for field <- Correlation.indexed() do
      index_opts = if is_list(field.index), do: field.index, else: []
      create(index(:atelier_traces, [field.name], Keyword.put(index_opts, :prefix, prefix)))
    end

    create table(:atelier_events, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :trace_id,
        references(:atelier_traces, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:seq, :integer, null: false)
      add(:type, :string, null: false)
      add(:payload, :map, null: false, default: %{})
      add(:inserted_at, :utc_datetime_usec, null: false)
    end

    create(unique_index(:atelier_events, [:trace_id, :seq], prefix: prefix))
    create(index(:atelier_events, [:type], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)
    drop_if_exists(table(:atelier_events, prefix: prefix))
    drop_if_exists(table(:atelier_traces, prefix: prefix))
  end
end

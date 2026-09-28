defmodule Atelier.Migrations.V1 do
  @moduledoc """
  The whole schema, in one migration.

  This library reached version 24 before anything was released, and those 24
  files were a record of how the schema was *discovered* rather than what it
  is: a table renamed wholesale, an experiments feature added and removed, a
  column called `construction_path` that became `origin`, and hash repairs for
  a writer that has since been fixed. Nobody outside this repository had run
  any of them, so keeping that history cost four compatibility shims and
  roughly nineteen hundred lines to describe a schema this file describes once.

  Squashing is only safe while it is true that nobody has run the old ones. It
  was true here, exactly once, and this is that moment being spent.

  ## Correlation

  `atelier_traces` gains one typed column per field the host declared in
  `config :atelier, correlation:`, plus an index for each one marked
  `index: true`. That is why this migration reads `Atelier.Correlation` rather
  than naming any field: the columns belong to the host, not to this library.

  Internal. The public API is `Atelier.migrate/1`.
  """

  use Ecto.Migration

  alias Atelier.Correlation

  def up(opts \\ []) do
    prefix = opts[:prefix]

    create table(:atelier_actors, primary_key: false, prefix: prefix) do
      add(:id, :string, primary_key: true)
      add(:label, :string)
      add(:last_seen_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create table(:atelier_agents, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:key, :string, null: false)
      add(:name, :string)
      add(:description, :text)
      add(:origin, :string)
      add(:active_version_id, :binary_id)
      add(:draft_version_id, :binary_id)
      add(:archived_at, :utc_datetime_usec)
      add(:draft_held_by, :string)
      add(:draft_held_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_agents, [:key], prefix: prefix))

    create table(:atelier_agent_versions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:version, :integer, null: false)
      add(:status, :string, null: false, default: "draft")
      add(:definition, :map, null: false, default: %{})
      add(:content_hash, :string, null: false)
      add(:format_version, :integer)
      add(:changelog, :text)
      add(:parent_version_id, :binary_id)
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

    create(index(:atelier_agent_versions, [:agent_id, :status], prefix: prefix))
    create(unique_index(:atelier_agent_versions, [:agent_id, :version], prefix: prefix))
    create(index(:atelier_agent_versions, [:content_hash], prefix: prefix))

    create table(:atelier_chains, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:key, :string, null: false)
      add(:name, :string)
      add(:description, :text)
      add(:active_version_id, :binary_id)
      add(:draft_version_id, :binary_id)
      add(:archived_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_chains, [:key], prefix: prefix))

    create table(:atelier_chain_versions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:version, :integer, null: false)
      add(:status, :string, null: false, default: "draft")
      add(:steps, {:array, :map}, null: false, default: [])
      add(:content_hash, :string, null: false)
      add(:changelog, :text)
      add(:published_at, :utc_datetime_usec)
      add(:published_by, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_chain_versions, [:chain_id, :version], prefix: prefix))
    create(index(:atelier_chain_versions, [:content_hash], prefix: prefix))

    # A composition is what a chain was, generalised: a set of nodes and the
    # edges between them, with a pattern saying which shapes are legal. A chain
    # is the linear case.
    create table(:atelier_compositions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:key, :string, null: false)
      add(:name, :string)
      add(:description, :text)
      add(:pattern, :string, null: false, default: "chain")
      add(:active_version_id, :binary_id)
      add(:draft_version_id, :binary_id)
      add(:archived_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_compositions, [:key], prefix: prefix))
    create(index(:atelier_compositions, [:pattern], prefix: prefix))

    # `topology` holds `%{"nodes" => [...], "edges" => [...]}`. A node carries a
    # generated `id` that never changes, a `label` a person reads, the agent it
    # runs, and what it reads from and writes to the run's shared state. An edge
    # is `%{"from" => id, "to" => id}` and may carry a condition.
    #
    # The pattern decides which topologies are legal and renders the editor; the
    # engine only ever sees nodes and edges.
    create table(:atelier_composition_versions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:version, :integer, null: false)
      add(:status, :string, null: false, default: "draft")
      add(:pattern, :string, null: false, default: "chain")
      add(:topology, :map, null: false, default: %{})
      add(:content_hash, :string, null: false)
      add(:changelog, :text)
      add(:published_at, :utc_datetime_usec)
      add(:published_by, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(
      unique_index(:atelier_composition_versions, [:composition_id, :version], prefix: prefix)
    )

    create(index(:atelier_composition_versions, [:content_hash], prefix: prefix))

    create table(:atelier_change_requests, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      add(:title, :string, null: false)
      add(:description, :text)
      add(:candidate_version_id, :binary_id, null: false)
      add(:base_version_id, :binary_id)
      add(:target_environment, :string)
      add(:status, :string, null: false, default: "open")
      add(:author_id, :string, null: false)
      add(:opened_at, :utc_datetime_usec)
      add(:published_at, :utc_datetime_usec)
      add(:published_by, :string)
      add(:break_glass, :boolean, null: false, default: false)
      add(:break_glass_reason, :text)
      add(:test_run_id, :binary_id)
      add(:subject, :string, null: false, default: "agent")
      add(:chain_id, :binary_id)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_change_requests, [:agent_id, :status], prefix: prefix))
    create(index(:atelier_change_requests, [:chain_id, :status], prefix: prefix))

    create table(:atelier_change_request_events, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :change_request_id,
        references(:atelier_change_requests,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:type, :string, null: false)
      add(:actor_id, :string, null: false)
      add(:body, :text)
      add(:definition_hash, :string)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(index(:atelier_change_request_events, [:change_request_id], prefix: prefix))

    create table(:atelier_environment_transfers, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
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

    create(index(:atelier_environment_transfers, [:agent_key], prefix: prefix))
    create(index(:atelier_environment_transfers, [:inserted_at], prefix: prefix))

    create table(:atelier_environments, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:name, :string, null: false)
      add(:label, :string)
      add(:base_url, :string, null: false)
      add(:api_key_encrypted, :binary)
      add(:read_only, :boolean, null: false, default: false)
      add(:format_version, :integer)
      add(:last_seen_at, :utc_datetime_usec)
      add(:active, :boolean, null: false, default: true)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_environments, [:name], prefix: prefix))

    create table(:atelier_traces, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:agent_id, :string, null: false)
      add(:agent_key, :string)
      add(:agent_version_id, :binary_id)
      add(:kind, :string, null: false)
      add(:model, :string)
      add(:provider, :string)
      add(:status, :string, null: false, default: "running")
      add(:started_at, :utc_datetime_usec)
      add(:ended_at, :utc_datetime_usec)
      add(:event_count, :integer, null: false, default: 0)
      add(:tool_call_count, :integer, null: false, default: 0)
      add(:interaction_count, :integer, null: false, default: 0)
      add(:dropped_count, :integer, null: false, default: 0)
      add(:token_usage, :map, null: false, default: %{})
      add(:error, :text)
      add(:final_state, :map)
      add(:delegated, :boolean, null: false, default: false)
      add(:parent_trace_id, :binary_id)
      add(:delegation_call_id, :string)
      add(:chain_run_id, :binary_id)
      add(:step_run_id, :binary_id)
      add(:step_position, :integer)
      add(:step_name, :string)

      # As on `atelier_runs`. `composition_run_id` is what `chain_run_id`
      # becomes; `node_label` is a copy rather than a join, because a trace has
      # to stay readable after the node is relabelled or its composition
      # version is gone.
      add(:composition_run_id, :binary_id)
      add(:node_id, :string)
      add(:iteration, :integer)
      add(:node_label, :string)

      # One typed column per field the host declared, which is why this
      # migration reads the declaration rather than naming any field.
      for field <- Correlation.fields() do
        add(field.name, field.column_type)
      end

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_traces, [:agent_key, :inserted_at], prefix: prefix))

    create(
      index(:atelier_traces, [:composition_run_id],
        prefix: prefix,
        where: "composition_run_id IS NOT NULL"
      )
    )

    create(index(:atelier_traces, [:chain_run_id], prefix: prefix))
    create(index(:atelier_traces, [:delegated], prefix: prefix, where: "delegated = true"))
    create(index(:atelier_traces, [:inserted_at], prefix: prefix))
    create(index(:atelier_traces, [:kind], prefix: prefix))

    create(
      index(:atelier_traces, [:parent_trace_id],
        prefix: prefix,
        where: "parent_trace_id IS NOT NULL"
      )
    )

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

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(unique_index(:atelier_events, [:trace_id, :seq], prefix: prefix))
    create(index(:atelier_events, [:type], prefix: prefix))

    create table(:atelier_fixtures, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :nilify_all, prefix: prefix)
      )

      add(:name, :string, null: false)
      add(:description, :text)
      add(:input, :map, null: false, default: %{})
      add(:source, :string, null: false, default: "manual")
      add(:source_ref, :map, null: false, default: %{})
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      # A composition is what a chain becomes. Both columns exist while the two
      # run side by side; `chain_id` goes with the chain tables in 2.10.
      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        )
      )

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_fixtures, [:agent_id], prefix: prefix))

    create(
      unique_index(:atelier_fixtures, [:agent_id, :name],
        prefix: prefix,
        where: "agent_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_fixtures, [:chain_id, :name],
        prefix: prefix,
        where: "chain_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_fixtures, [:tool_name, :name],
        prefix: prefix,
        where: "tool_name IS NOT NULL"
      )
    )

    create table(:atelier_middleware_contracts, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:name, :string, null: false)
      add(:version, :integer, null: false, default: 1)
      add(:description, :text)
      add(:options, :map, default: fragment("'[]'::jsonb"))
      add(:status, :string, null: false, default: "awaiting_implementation")
      add(:mutates_state, :boolean, null: false, default: false)
      add(:content_hash, :string)
      add(:changelog, :text)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_middleware_contracts, [:name, :version], prefix: prefix))

    create table(:atelier_runs, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      add(:version_id, :binary_id)
      add(:definition_hash, :string)

      add(
        :fixture_id,
        references(:atelier_fixtures, type: :binary_id, on_delete: :nilify_all, prefix: prefix)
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
      add(:execution, :map)
      add(:mode, :string, default: "replay")
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      # A composition is what a chain becomes. Both columns exist while the two
      # run side by side; `chain_id` goes with the chain tables in 2.10.
      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        )
      )

      add(:step_position, :integer)

      # A run is a node in a graph, not a step in a line. `node_id` names the
      # node in the composition version's topology; `iteration` counts visits,
      # because a loop reaches the same node more than once; and a join node
      # has several predecessors, which `parent_run_id` alone cannot say.
      #
      # `step_position` is still written by the chain runner and goes when it
      # does, in item 2.10.
      add(:node_id, :string)
      add(:iteration, :integer)
      add(:predecessor_run_ids, {:array, :binary_id}, null: false, default: [])

      add(:target_kind, :string)
      add(:target_ref, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_runs, [:agent_id, :inserted_at], prefix: prefix))

    create(
      unique_index(:atelier_runs, [:agent_id, :seq],
        prefix: prefix,
        where: "agent_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_runs, [:chain_id, :seq],
        prefix: prefix,
        where: "chain_id IS NOT NULL"
      )
    )

    create(index(:atelier_runs, [:fixture_id], prefix: prefix))
    create(index(:atelier_runs, [:parent_run_id], prefix: prefix))

    create(
      unique_index(:atelier_runs, [:tool_name, :seq],
        prefix: prefix,
        where: "tool_name IS NOT NULL"
      )
    )

    create table(:atelier_test_cases, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      add(:name, :string, null: false)
      add(:description, :text)

      add(
        :fixture_id,
        references(:atelier_fixtures, type: :binary_id, on_delete: :nilify_all, prefix: prefix)
      )

      add(:assertions, {:array, :map}, null: false, default: [])
      add(:samples, :integer, null: false, default: 1)
      add(:pass_threshold, :integer, null: false, default: 1)
      add(:required, :boolean, null: false, default: false)
      add(:status, :string, null: false, default: "active")
      add(:quarantined_at, :utc_datetime_usec)
      add(:quarantine_reason, :text)
      add(:retired_at, :utc_datetime_usec)
      add(:retired_reason, :text)
      add(:origin, :string, null: false, default: "ui")
      add(:cassette, :map)
      add(:cassette_model, :string)
      add(:cassette_recorded_at, :utc_datetime_usec)
      add(:cassette_pending_review, :boolean, null: false, default: false)
      add(:cassette_pending_detail, :text)
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)
      add(:arguments, :map)
      add(:tool_stubs, :map, default: %{})
      add(:test_class, :string, default: "stubbed")

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      # A composition is what a chain becomes. Both columns exist while the two
      # run side by side; `chain_id` goes with the chain tables in 2.10.
      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        )
      )

      timestamps(type: :utc_datetime_usec)
    end

    create(
      unique_index(:atelier_test_cases, [:agent_id, :name],
        prefix: prefix,
        where: "agent_id IS NOT NULL"
      )
    )

    create(index(:atelier_test_cases, [:agent_id, :status], prefix: prefix))

    create(
      unique_index(:atelier_test_cases, [:chain_id, :name],
        prefix: prefix,
        where: "chain_id IS NOT NULL"
      )
    )

    create(index(:atelier_test_cases, [:subject], prefix: prefix))

    create(
      unique_index(:atelier_test_cases, [:tool_name, :name],
        prefix: prefix,
        where: "tool_name IS NOT NULL"
      )
    )

    create table(:atelier_test_runs, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      add(:agent_version_id, :binary_id)
      add(:definition_hash, :string)
      add(:suite_revision_id, :binary_id)
      add(:started_at, :utc_datetime_usec)
      add(:finished_at, :utc_datetime_usec)
      add(:total, :integer, null: false, default: 0)
      add(:passed, :integer, null: false, default: 0)
      add(:failed, :integer, null: false, default: 0)
      add(:skipped, :integer, null: false, default: 0)
      add(:required_failed, :integer, null: false, default: 0)
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      # A composition is what a chain becomes. Both columns exist while the two
      # run side by side; `chain_id` goes with the chain tables in 2.10.
      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        )
      )

      add(:target_kind, :string)
      add(:target_ref, :string)
      add(:selection, {:array, :binary_id}, null: false, default: [])
      add(:partial, :boolean, null: false, default: false)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_test_runs, [:agent_id, :inserted_at], prefix: prefix))

    create table(:atelier_test_results, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :test_run_id,
        references(:atelier_test_runs, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:test_case_id, :binary_id, null: false)
      add(:outcome, :string, null: false)
      add(:samples_run, :integer, null: false, default: 0)
      add(:samples_passed, :integer, null: false, default: 0)
      add(:assertion_results, {:array, :map}, null: false, default: [])
      add(:run_ids, {:array, :binary_id}, null: false, default: [])
      add(:required, :boolean, null: false, default: false)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(index(:atelier_test_results, [:test_case_id], prefix: prefix))
    create(index(:atelier_test_results, [:test_run_id], prefix: prefix))

    create table(:atelier_test_suite_revisions, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      add(:revision, :integer, null: false)
      add(:case_ids, {:array, :binary_id}, null: false, default: [])
      add(:content_hash, :string, null: false)
      add(:subject, :string, null: false, default: "agent")

      add(
        :chain_id,
        references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
      )

      # A composition is what a chain becomes. Both columns exist while the two
      # run side by side; `chain_id` goes with the chain tables in 2.10.
      add(
        :composition_id,
        references(:atelier_compositions,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        )
      )

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(
      unique_index(:atelier_test_suite_revisions, [:agent_id, :revision],
        prefix: prefix,
        where: "agent_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_test_suite_revisions, [:chain_id, :revision],
        prefix: prefix,
        where: "chain_id IS NOT NULL"
      )
    )

    create table(:atelier_tool_contracts, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:name, :string, null: false)
      add(:version, :integer, null: false, default: 1)
      add(:description, :text)
      add(:input_schema, :map, null: false, default: %{})
      add(:status, :string, null: false, default: "awaiting_implementation")
      add(:side_effect_free, :boolean, null: false, default: false)
      add(:sandbox_mode, :map)
      add(:content_hash, :string, null: false)
      add(:changelog, :text)
      add(:inputs, :map, default: fragment("'[]'::jsonb"))
      add(:output, :map)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:atelier_tool_contracts, [:name, :version], prefix: prefix))
    create(index(:atelier_tool_contracts, [:status], prefix: prefix))

    create table(:atelier_version_activations, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :agent_id,
        references(:atelier_agents, type: :binary_id, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:version_id, :binary_id, null: false)
      add(:scope, :string, null: false, default: "global")
      add(:scope_id, :string)
      add(:percentage, :integer, null: false, default: 100)
      add(:activated_at, :utc_datetime_usec, null: false)
      add(:activated_by, :string)
      add(:deactivated_at, :utc_datetime_usec)
      add(:reason, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:atelier_version_activations, [:agent_id, :deactivated_at], prefix: prefix))

    create(
      unique_index(:atelier_fixtures, [:composition_id, :name],
        prefix: prefix,
        where: "composition_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_test_cases, [:composition_id, :name],
        prefix: prefix,
        where: "composition_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_runs, [:composition_id, :seq],
        prefix: prefix,
        where: "composition_id IS NOT NULL"
      )
    )

    create(
      unique_index(:atelier_test_suite_revisions, [:composition_id, :revision],
        prefix: prefix,
        where: "composition_id IS NOT NULL"
      )
    )

    # A node's run row is its claim. Two drivers, or two tasks in one fan-out,
    # race to insert it and exactly one wins; the loser reads the violation and
    # knows somebody else has the node. Atomic without a lock, and it leaves
    # the evidence behind — the run that claimed it is the run that happened.
    create(
      unique_index(:atelier_runs, [:parent_run_id, :node_id, :iteration],
        prefix: prefix,
        where: "parent_run_id IS NOT NULL AND node_id IS NOT NULL"
      )
    )

    # The declared correlation fields that asked to be indexed.
    for field <- Correlation.fields(), field.index do
      opts = if is_list(field.index), do: field.index, else: []
      create(index(:atelier_traces, [field.name], [prefix: prefix] ++ opts))
    end

    :ok
  end

  def down(opts \\ []) do
    prefix = opts[:prefix]

    for table <- [
          :atelier_version_activations,
          :atelier_test_results,
          :atelier_test_suite_revisions,
          :atelier_test_runs,
          :atelier_test_cases,
          :atelier_runs,
          :atelier_fixtures,
          :atelier_events,
          :atelier_traces,
          :atelier_environment_transfers,
          :atelier_environments,
          :atelier_change_request_events,
          :atelier_change_requests,
          :atelier_composition_versions,
          :atelier_compositions,
          :atelier_chain_versions,
          :atelier_chains,
          :atelier_agent_versions,
          :atelier_agents,
          :atelier_middleware_contracts,
          :atelier_tool_contracts,
          :atelier_actors
        ] do
      drop_if_exists(table(table, prefix: prefix))
    end

    :ok
  end
end

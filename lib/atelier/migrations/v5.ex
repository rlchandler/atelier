defmodule Atelier.Migrations.V5 do
  @moduledoc """
  Test cases, suite revisions, and the results of running them.

  A case is an input plus assertions. It belongs to the **agent**, not to a
  version — that is the whole point of a regression library: a case written while
  iterating on v3 is still asserting against v11, and a suite that only checked
  the most recent change would be a smoke test with extra steps.

  `samples` and `pass_threshold` exist because one sample of a stochastic system
  is an anecdote. `required` is the sharp tool: a required case blocks a publish,
  and it should be earned by a case that caught something real.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_test_cases, primary_key: false, prefix: prefix) do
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

      add(:name, :string, null: false)
      add(:description, :text)

      add(
        :fixture_id,
        references(:agent_builder_fixtures,
          type: :binary_id,
          on_delete: :nilify_all,
          prefix: prefix
        )
      )

      # [{tier, kind, config}]. Several per case: "called the right tool" and
      # "stayed under 400 tokens" are separate claims about the same answer.
      add(:assertions, {:array, :map}, null: false, default: [])

      add(:samples, :integer, null: false, default: 1)
      add(:pass_threshold, :integer, null: false, default: 1)
      add(:required, :boolean, null: false, default: false)

      # `quarantined` is a demotion, not a mute: the case keeps running and keeps
      # reporting, it just stops blocking. A suite people stop trusting is worse
      # than no suite, and the fastest way to lose that trust is one flaky case
      # blocking a publish at the wrong moment.
      add(:status, :string, null: false, default: "active")
      add(:quarantined_at, :utc_datetime_usec)
      add(:quarantine_reason, :text)
      add(:retired_at, :utc_datetime_usec)
      add(:retired_reason, :text)

      add(:origin, :string, null: false, default: "ui")

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_test_cases, [:agent_id, :name], prefix: prefix))
    create(index(:agent_builder_test_cases, [:agent_id, :status], prefix: prefix))

    # An immutable snapshot of which cases existed when a suite ran, so a
    # published version can record what it was actually checked against — and
    # still say so a year later, after cases have been added and retired.
    create table(:agent_builder_test_suite_revisions, primary_key: false, prefix: prefix) do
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

      add(:revision, :integer, null: false)
      add(:case_ids, {:array, :binary_id}, null: false, default: [])
      add(:content_hash, :string, null: false)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(
      unique_index(:agent_builder_test_suite_revisions, [:agent_id, :revision], prefix: prefix)
    )

    create table(:agent_builder_test_runs, primary_key: false, prefix: prefix) do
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

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:agent_builder_test_runs, [:agent_id, :inserted_at], prefix: prefix))

    create table(:agent_builder_test_results, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :test_run_id,
        references(:agent_builder_test_runs,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:test_case_id, :binary_id, null: false)

      add(:outcome, :string, null: false)
      add(:samples_run, :integer, null: false, default: 0)
      add(:samples_passed, :integer, null: false, default: 0)

      # Per assertion, so a failure names the claim that broke rather than only
      # the case that contained it.
      add(:assertion_results, {:array, :map}, null: false, default: [])

      # The run rows this result came from, so a failure is one click from the
      # actual request and response.
      add(:run_ids, {:array, :binary_id}, null: false, default: [])
      add(:required, :boolean, null: false, default: false)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(index(:agent_builder_test_results, [:test_run_id], prefix: prefix))
    create(index(:agent_builder_test_results, [:test_case_id], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_test_results, prefix: prefix))
    drop(table(:agent_builder_test_runs, prefix: prefix))
    drop(table(:agent_builder_test_suite_revisions, prefix: prefix))
    drop(table(:agent_builder_test_cases, prefix: prefix))
  end
end

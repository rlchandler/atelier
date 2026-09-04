defmodule Atelier.Migrations.V6 do
  @moduledoc """
  Change requests, their review trail, and what is live for whom.

  A change request is the in-app pull request, and the only path to production.
  There is deliberately no direct publish: a button added now "to be gated later"
  never gets gated.

  The review trail is **append-only events**, not a mutable status field with a
  history bolted on. A record that can be edited into agreement with its
  conclusion is not a record, and the one thing an approval has to survive is
  someone changing what was approved.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_change_requests, primary_key: false, prefix: prefix) do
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

      # An emergency publish that skipped approval. Permanent on the row, because
      # the deterrent is that it stays visible — not that it is hard to do.
      add(:break_glass, :boolean, null: false, default: false)
      add(:break_glass_reason, :text)

      # The suite result cited as evidence, and whether it permitted a publish.
      add(:test_run_id, :binary_id)

      timestamps(type: :utc_datetime_usec)
    end

    create(index(:agent_builder_change_requests, [:agent_id, :status], prefix: prefix))

    create table(:agent_builder_change_request_events, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(
        :change_request_id,
        references(:agent_builder_change_requests,
          type: :binary_id,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:type, :string, null: false)
      add(:actor_id, :string, null: false)
      add(:body, :text)

      # An approval binds to the definition it approved, not to the request. Edit
      # the candidate and the approval no longer applies — which is the whole
      # point, because otherwise "approved" drifts away from what ships.
      add(:definition_hash, :string)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(index(:agent_builder_change_request_events, [:change_request_id], prefix: prefix))

    create table(:agent_builder_version_activations, primary_key: false, prefix: prefix) do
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

      add(:version_id, :binary_id, null: false)

      # Global unless scoped. `percentage` is how a version is let out gradually;
      # 0 means published but routing to nobody, which is how the mechanism gets
      # watched before it carries traffic.
      add(:scope, :string, null: false, default: "global")
      add(:scope_id, :string)
      add(:percentage, :integer, null: false, default: 100)

      add(:activated_at, :utc_datetime_usec, null: false)
      add(:activated_by, :string)
      add(:deactivated_at, :utc_datetime_usec)
      add(:reason, :string)

      timestamps(type: :utc_datetime_usec)
    end

    create(
      index(:agent_builder_version_activations, [:agent_id, :deactivated_at], prefix: prefix)
    )
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(table(:agent_builder_version_activations, prefix: prefix))
    drop(table(:agent_builder_change_request_events, prefix: prefix))
    drop(table(:agent_builder_change_requests, prefix: prefix))
  end
end

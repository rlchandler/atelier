defmodule Atelier.Migrations.V15 do
  @moduledoc """
  Fixtures, cases, runs, and suite runs learn what they are about.

  Each of those tables was written for an agent, and a tool case was already
  squeezed in beside it with a nullable `agent_id`. This makes the shape
  explicit: a `subject` column says `agent`, `tool`, or `chain`, and the key
  that subject needs sits beside it. Every existing row reads back as an agent
  row, because that is what it was.

  Two more things ride along. A run and a suite run record their **target** —
  the draft, the version, or the unsaved working copy they ran against —
  because "what did this run" is the first question a reader asks and a hash
  alone does not answer it. And a suite run records its **selection** and
  whether it was **partial**, so a green run of two hand-picked cases cannot be
  mistaken for a green suite.

  Uniqueness moves from `(agent_id, name)` to one partial index per subject: the
  old index was null-permissive, which would have let every tool fixture share
  a name.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    chain = fn ->
      references(:atelier_chains, type: :binary_id, on_delete: :delete_all, prefix: prefix)
    end

    alter table(:atelier_fixtures, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)
      add(:chain_id, chain.())
    end

    drop_if_exists(unique_index(:atelier_fixtures, [:agent_id, :name], prefix: prefix))

    create(
      unique_index(:atelier_fixtures, [:agent_id, :name],
        where: "agent_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:atelier_fixtures, [:tool_name, :name],
        where: "tool_name IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:atelier_fixtures, [:chain_id, :name],
        where: "chain_id IS NOT NULL",
        prefix: prefix
      )
    )

    alter table(:atelier_test_cases, prefix: prefix) do
      add(:chain_id, chain.())
    end

    create(
      unique_index(:atelier_test_cases, [:chain_id, :name],
        where: "chain_id IS NOT NULL",
        prefix: prefix
      )
    )

    alter table(:atelier_runs, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)
      add(:chain_id, chain.())
      # A chain's step runs hang off the chain-level run by `parent_run_id`;
      # this says which step each one was.
      add(:step_position, :integer)
      add(:target_kind, :string)
      add(:target_ref, :string)
    end

    execute(
      "ALTER TABLE #{qualified(prefix, "atelier_runs")} ALTER COLUMN agent_id DROP NOT NULL",
      "ALTER TABLE #{qualified(prefix, "atelier_runs")} ALTER COLUMN agent_id SET NOT NULL"
    )

    drop_if_exists(unique_index(:atelier_runs, [:agent_id, :seq], prefix: prefix))

    create(
      unique_index(:atelier_runs, [:agent_id, :seq],
        where: "agent_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:atelier_runs, [:tool_name, :seq],
        where: "tool_name IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:atelier_runs, [:chain_id, :seq],
        where: "chain_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(index(:atelier_runs, [:parent_run_id], prefix: prefix))

    alter table(:atelier_test_runs, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)
      add(:chain_id, chain.())
      add(:target_kind, :string)
      add(:target_ref, :string)
      add(:selection, {:array, :binary_id}, null: false, default: [])
      add(:partial, :boolean, null: false, default: false)
    end

    alter table(:atelier_test_suite_revisions, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:chain_id, chain.())
    end

    execute(
      "ALTER TABLE #{qualified(prefix, "atelier_test_suite_revisions")} ALTER COLUMN agent_id DROP NOT NULL",
      "ALTER TABLE #{qualified(prefix, "atelier_test_suite_revisions")} ALTER COLUMN agent_id SET NOT NULL"
    )

    drop_if_exists(
      unique_index(:atelier_test_suite_revisions, [:agent_id, :revision], prefix: prefix)
    )

    create(
      unique_index(:atelier_test_suite_revisions, [:agent_id, :revision],
        where: "agent_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:atelier_test_suite_revisions, [:chain_id, :revision],
        where: "chain_id IS NOT NULL",
        prefix: prefix
      )
    )
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop_if_exists(
      unique_index(:atelier_test_suite_revisions, [:chain_id, :revision], prefix: prefix)
    )

    drop_if_exists(
      unique_index(:atelier_test_suite_revisions, [:agent_id, :revision], prefix: prefix)
    )

    create(unique_index(:atelier_test_suite_revisions, [:agent_id, :revision], prefix: prefix))

    alter table(:atelier_test_suite_revisions, prefix: prefix) do
      remove(:subject)
      remove(:chain_id)
    end

    alter table(:atelier_test_runs, prefix: prefix) do
      remove(:subject)
      remove(:tool_name)
      remove(:chain_id)
      remove(:target_kind)
      remove(:target_ref)
      remove(:selection)
      remove(:partial)
    end

    drop_if_exists(index(:atelier_runs, [:parent_run_id], prefix: prefix))
    drop_if_exists(unique_index(:atelier_runs, [:chain_id, :seq], prefix: prefix))
    drop_if_exists(unique_index(:atelier_runs, [:tool_name, :seq], prefix: prefix))
    drop_if_exists(unique_index(:atelier_runs, [:agent_id, :seq], prefix: prefix))
    execute("DELETE FROM #{qualified(prefix, "atelier_runs")} WHERE agent_id IS NULL")
    create(unique_index(:atelier_runs, [:agent_id, :seq], prefix: prefix))
    execute("ALTER TABLE #{qualified(prefix, "atelier_runs")} ALTER COLUMN agent_id SET NOT NULL")

    alter table(:atelier_runs, prefix: prefix) do
      remove(:subject)
      remove(:tool_name)
      remove(:chain_id)
      remove(:step_position)
      remove(:target_kind)
      remove(:target_ref)
    end

    drop_if_exists(unique_index(:atelier_test_cases, [:chain_id, :name], prefix: prefix))

    alter table(:atelier_test_cases, prefix: prefix) do
      remove(:chain_id)
    end

    drop_if_exists(unique_index(:atelier_fixtures, [:chain_id, :name], prefix: prefix))
    drop_if_exists(unique_index(:atelier_fixtures, [:tool_name, :name], prefix: prefix))
    drop_if_exists(unique_index(:atelier_fixtures, [:agent_id, :name], prefix: prefix))
    create(unique_index(:atelier_fixtures, [:agent_id, :name], prefix: prefix))

    alter table(:atelier_fixtures, prefix: prefix) do
      remove(:subject)
      remove(:tool_name)
      remove(:chain_id)
    end
  end

  defp qualified(nil, table), do: table
  defp qualified(prefix, table), do: "#{prefix}.#{table}"
end

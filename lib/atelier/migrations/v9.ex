defmodule Atelier.Migrations.V9 do
  @moduledoc """
  Tool cases: exercising a tool on its own, in the same table as everything else.

  A tool case could have had its own tables — an experiment, its cases, its runs.
  It does not, deliberately. A parallel model would mean two suites, two runners,
  and two reports, and the first time somebody asked "did everything pass" they
  would have to check both and remember which was which.

  So a case gains a **subject**. An agent case has a fixture and asks a model
  something. A tool case has arguments and asks an implementation something. They
  share a table, a runner, a suite revision, and one report.

  `agent_id` becomes nullable because a tool belongs to no agent — it is a shared
  thing several agents call, and hanging its cases off whichever agent happened to
  be open would make them look like that agent's business.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_test_cases, prefix: prefix) do
      add(:subject, :string, null: false, default: "agent")
      add(:tool_name, :string)
      add(:arguments, :map)
    end

    # A tool case has no agent, so the old NOT NULL has to go.
    execute(
      "ALTER TABLE #{qualified(prefix)} ALTER COLUMN agent_id DROP NOT NULL",
      "ALTER TABLE #{qualified(prefix)} ALTER COLUMN agent_id SET NOT NULL"
    )

    # The old uniqueness was (agent_id, name), which is null-permissive in
    # Postgres — every tool case would have been allowed to share a name. Names
    # are unique per subject instead.
    drop_if_exists(unique_index(:agent_builder_test_cases, [:agent_id, :name], prefix: prefix))

    create(
      unique_index(:agent_builder_test_cases, [:agent_id, :name],
        where: "agent_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(
      unique_index(:agent_builder_test_cases, [:tool_name, :name],
        where: "tool_name IS NOT NULL",
        prefix: prefix
      )
    )

    create(index(:agent_builder_test_cases, [:subject], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop_if_exists(index(:agent_builder_test_cases, [:subject], prefix: prefix))
    drop_if_exists(unique_index(:agent_builder_test_cases, [:tool_name, :name], prefix: prefix))

    drop_if_exists(
      unique_index(:agent_builder_test_cases, [:agent_id, :name],
        where: "agent_id IS NOT NULL",
        prefix: prefix
      )
    )

    create(unique_index(:agent_builder_test_cases, [:agent_id, :name], prefix: prefix))

    execute("ALTER TABLE #{qualified(prefix)} ALTER COLUMN agent_id SET NOT NULL")

    alter table(:agent_builder_test_cases, prefix: prefix) do
      remove(:subject)
      remove(:tool_name)
      remove(:arguments)
    end
  end

  defp qualified(nil), do: "public.agent_builder_test_cases"
  defp qualified(prefix), do: "#{prefix}.agent_builder_test_cases"
end

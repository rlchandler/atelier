defmodule Atelier.Migrations.V13 do
  @moduledoc """
  The whole run, not just its last message.

  A run row held one `request` and one `response`, which is the shape of a single
  provider call. An agent run is several: a model call, the tools it asked for,
  what it was told, another model call. "Why did it do that" is the question an
  experiment exists to answer, and the answer is in the turns.

  `response` stays and still holds the final message — every existing row, every
  existing assertion, and the comparison view all read it. `execution` is the new
  record beside it, and a replay run writes one interaction into it so a reader
  never has to ask which shape they are looking at.

  Two columns rather than one so this is additive: nothing already recorded
  becomes unreadable, and a deployment that rolls back does not lose the runs it
  made while it was forward.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_runs, prefix: prefix) do
      add(:execution, :map)
      # `:replay`, `:stubbed`, `:integration` — recorded because a passing run
      # means something different in each, and a reader cannot tell from the
      # transcript whether a tool result came from a stub or from the thing.
      add(:mode, :string, default: "replay")
    end

    alter table(:agent_builder_test_cases, prefix: prefix) do
      # A stub is half a scenario; the assertions are the other half. They live
      # together because apart they are the same statement made twice.
      add(:tool_stubs, :map, default: "{}")
      add(:test_class, :string, default: "stubbed")
    end

    # Middleware, as data. A definition that describes the prompt and the tools
    # and says nothing about the middleware describes about half an agent.
    create table(:agent_builder_middleware_contracts, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)
      add(:name, :string, null: false)
      add(:version, :integer, null: false, default: 1)
      add(:description, :text)
      add(:options, :map, default: "[]")
      add(:status, :string, null: false, default: "awaiting_implementation")

      # A locked entry cannot be left out of a published definition. This is what
      # turns "observability must always run" from a convention somebody
      # remembers into something the publish gate enforces.
      add(:locked, :boolean, null: false, default: false)
      add(:mutates_state, :boolean, null: false, default: false)

      add(:content_hash, :string)
      add(:changelog, :text)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_middleware_contracts, [:name, :version], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_runs, prefix: prefix) do
      remove(:execution)
      remove(:mode)
    end

    alter table(:agent_builder_test_cases, prefix: prefix) do
      remove(:tool_stubs)
      remove(:test_class)
    end

    drop(table(:agent_builder_middleware_contracts, prefix: prefix))
  end
end

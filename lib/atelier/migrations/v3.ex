defmodule Atelier.Migrations.V3 do
  @moduledoc """
  Tool contracts.

  A contract is the model-facing half of a tool — name, description, input
  schema — and it is versioned like everything else here, because changing what
  a tool claims to do changes agent behaviour as surely as changing a prompt.

  `sandbox_mode` records how a side-effecting tool may be invoked safely: a
  scratch workspace, a dry-run flag, a throwaway namespace. It is nullable, and
  a null means "never invoke this one" rather than "invoke it freely" — the
  conservative reading is the only safe default when the tool in question might
  be `run_opentofu`.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    create table(:agent_builder_tool_contracts, primary_key: false, prefix: prefix) do
      add(:id, :binary_id, primary_key: true)

      add(:name, :string, null: false)
      add(:version, :integer, null: false, default: 1)
      add(:description, :text)
      add(:input_schema, :map, null: false, default: %{})

      # Set when the contract has no implementation yet. Authoring a contract
      # first is a supported flow; publishing one is not.
      add(:status, :string, null: false, default: "awaiting_implementation")

      add(:side_effect_free, :boolean, null: false, default: false)
      add(:sandbox_mode, :map)

      add(:content_hash, :string, null: false)
      add(:changelog, :text)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:agent_builder_tool_contracts, [:name, :version], prefix: prefix))
    create(index(:agent_builder_tool_contracts, [:status], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    drop(table(:agent_builder_tool_contracts, prefix: Keyword.get(opts, :prefix)))
  end
end

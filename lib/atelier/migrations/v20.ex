defmodule Atelier.Migrations.V20 do
  @moduledoc """
  A trace knows which chain run and step it belongs to.

  A chain's steps each produce a trace, and until now the only thing tying
  them together was a host correlation value, which the library cannot read.
  Four columns make the tie the library's own: the chain run, the step run
  that produced the trace, and the step's position and name. "Show me this
  run, step by step" is then one query.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:atelier_traces, prefix: prefix) do
      add(:chain_run_id, :binary_id)
      add(:step_run_id, :binary_id)
      add(:step_position, :integer)
      add(:step_name, :string)
    end

    create(index(:atelier_traces, [:chain_run_id], prefix: prefix))
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    drop(index(:atelier_traces, [:chain_run_id], prefix: prefix))

    alter table(:atelier_traces, prefix: prefix) do
      remove(:step_name)
      remove(:step_position)
      remove(:step_run_id)
      remove(:chain_run_id)
    end
  end
end

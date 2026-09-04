defmodule Atelier.Migrations.V10 do
  @moduledoc """
  A suite run does not have to belong to an agent.

  Tool cases belong to a tool, which several agents share, so a run of them
  belongs to no agent in particular. Attributing it to whichever agent happened
  to be open would put a result in a place nobody would think to look for it.

  Separate from V9 rather than folded into it: a migration somebody has already
  run is not ours to edit, for the same reason a published version is not.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    execute("ALTER TABLE #{qualified(opts)} ALTER COLUMN agent_id DROP NOT NULL")
  end

  @doc false
  def down(opts \\ []) do
    execute("ALTER TABLE #{qualified(opts)} ALTER COLUMN agent_id SET NOT NULL")
  end

  defp qualified(opts) do
    case Keyword.get(opts, :prefix) do
      nil -> "public.agent_builder_test_runs"
      prefix -> "#{prefix}.agent_builder_test_runs"
    end
  end
end

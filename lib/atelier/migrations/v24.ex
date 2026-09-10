defmodule Atelier.Migrations.V24 do
  @moduledoc """
  `construction_path` becomes `origin`, and says one of two things.

  The column was named for a question the library used to ask — *how does this
  host build this agent* — back when an agent existed in code and the database
  held a copy of it. Hosts answered in their own vocabulary: `factory`,
  `step_agent`, `dashboard_chat`, `library`. There is no code copy now, so the
  question has no meaning and the answers describe a world that is gone.

  What is left is where the agent came from, which is one of two things:
  `"authored"` for one written in the builder, `"imported"` for one a bundle
  brought in. Everything else backfills to `imported`, because that is how every
  agent that predates this arrived — adopted from code then, imported from the
  frozen bundle now, and either way not written by anybody in the builder.

  It reads alongside `atelier_agent_versions.origin`, which answers the same
  question about a single version. The agent's says how the agent first got
  here; the version's says how that version did.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    rename(table(:atelier_agents, prefix: prefix), :construction_path, to: :origin)

    # Ordered after the rename so it writes the column this migration just made,
    # rather than one a later reader would have to know the old name of.
    execute("""
    UPDATE #{qualified("atelier_agents", prefix)}
    SET origin = 'imported'
    WHERE origin IS NULL OR origin <> 'authored'
    """)
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    # The vocabulary it held before is not recoverable — the words were the
    # host's and the code that produced them is gone. The name goes back; what
    # the rows say does not.
    rename(table(:atelier_agents, prefix: prefix), :origin, to: :construction_path)
  end

  defp qualified(name, nil), do: ~s("#{name}")
  defp qualified(name, prefix), do: ~s("#{prefix}"."#{name}")
end

defmodule Atelier.Migrations.V23 do
  @moduledoc """
  Repair a version whose recorded hash disagrees with its definition.

  A definition written by hand — in a migration, in a bundle assembled
  elsewhere — used to be hashed as the map it arrived as rather than through
  the constructor a saved one goes through. A map that merely omits a field it
  does not set hashes differently from the same definition read back, so those
  rows carry a hash of something slightly other than what sits beside it.

  It matters because a hash is what everything downstream compares. An approval
  binds to a version's content hash; an import decides whether to skip by
  comparing hashes; a transfer says "identical" or "differs" on the same basis.
  A stored hash that is wrong makes all three quietly wrong about one agent.

  Which rows: v22's `atelier:assistant`, on any database that ran it before
  this. Written as a general repair rather than one `UPDATE` because the same
  mistake was possible through `Atelier.Migration.import_definitions/2`, and a
  host that used it has rows we cannot name from here.

  ## Recomputing in SQL, not in Elixir

  The hash is a sha256 of the definition's canonical form — every map turned
  into a sorted list of `[key, value]` pairs, then JSON. That is
  `Atelier.Definition.canonical_form/1`, and reproducing it in SQL would be a
  second implementation of the one thing that must never have two. So this
  reads each row, recomputes with the library's own function, and writes back
  only where they differ.

  That means this migration calls library code, which the moduledoc on
  `Atelier.Migration` otherwise warns against. It is safe here for the reason
  the rule exists: the risk is a *changing* function producing a different
  answer years later, and this migration's whole purpose is to make the stored
  value agree with whatever that function says. If the hash function changes,
  the correct behaviour for an old database is to be re-repaired, not to keep a
  hash computed under rules nothing uses.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)
    table = table_name("atelier_agent_versions", prefix)

    %{rows: rows} =
      repo().query!("SELECT id, definition, content_hash FROM #{table}", [])

    for [id, definition, stored] <- rows,
        is_map(definition),
        correct = canonical_hash(definition),
        correct != stored do
      repo().query!("UPDATE #{table} SET content_hash = $1 WHERE id = $2", [correct, id])
    end

    :ok
  end

  # Nothing to undo. The previous value was wrong about its own row, and there
  # is no version of this system that wants it back.
  @doc false
  def down(_opts \\ []), do: :ok

  defp canonical_hash(definition) do
    case Atelier.Definition.from_map(definition) do
      {:ok, parsed} -> Atelier.Definition.content_hash(parsed)
      _ -> nil
    end
  end

  defp table_name(name, nil), do: ~s("#{name}")
  defp table_name(name, prefix), do: ~s("#{prefix}"."#{name}")
end

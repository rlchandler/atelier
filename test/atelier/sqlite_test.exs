defmodule Atelier.SQLiteTest do
  @moduledoc "What only applies where the database is SQLite, against the real thing."

  use Atelier.Test.DataCase, async: false

  @moduletag :sqlite

  test "the suite's Repo is the dialect's, and passes its own boot check" do
    assert Atelier.Dialect.current() == Atelier.Dialect.SQLite
    assert :ok = Atelier.Dialect.SQLite.check!(Atelier.TestRepo)
  end

  test "the database was created to reclaim space, and pruning asks it to" do
    assert %{rows: [[2]]} = Atelier.TestRepo.query!("PRAGMA auto_vacuum")

    {:ok, trace} =
      Atelier.Traces.insert_trace(%{
        agent_id: "old",
        kind: "chat",
        status: "completed",
        started_at: DateTime.utc_now()
      })

    ten_days_ago = DateTime.add(DateTime.utc_now(), -10 * 86_400, :second)
    Atelier.TestRepo.update_all(Atelier.Schema.Trace, set: [inserted_at: ten_days_ago])

    assert {1, _} = Atelier.prune_traces(7)
    assert Atelier.trace(trace.id) == nil
  end

  test "a migration with a prefix is refused" do
    assert_raise ArgumentError, ~r/no schemas/, fn ->
      Atelier.Migration.up(prefix: "elsewhere")
    end
  end
end

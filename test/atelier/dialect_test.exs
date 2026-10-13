defmodule Atelier.DialectTest do
  @moduledoc """
  What differs between Postgres and SQLite, held to what each promises — and,
  on SQLite, the refusals that keep Atelier correct on a single writer.
  """

  use ExUnit.Case, async: true

  alias Atelier.Dialect
  alias Atelier.Dialect.Postgres
  alias Atelier.Dialect.SQLite

  defmodule FakeRepo do
    def config, do: Process.get(:fake_repo_config, [])

    def query("SELECT sqlite_version()", _, _),
      do: {:ok, %{rows: [[Process.get(:fake_version, "3.45.1")]]}}

    def query("PRAGMA auto_vacuum", _, _),
      do: {:ok, %{rows: [[Process.get(:fake_auto_vacuum, 2)]]}}
  end

  describe "raw SQL, written once" do
    test "placeholders are rewritten for the database" do
      assert Dialect.sql(Postgres, "WHERE a = $1 AND b = $2") == "WHERE a = $1 AND b = $2"
      assert Dialect.sql(SQLite, "WHERE a = $1 AND b = $2") == "WHERE a = ?1 AND b = ?2"
    end

    test "a list parameter is an array on Postgres and one placeholder per value on SQLite" do
      assert Postgres.in_list("key", ["a", "b"], 1) == {"key = ANY($1)", [["a", "b"]]}
      assert SQLite.in_list("key", ["a", "b"], 3) == {"key IN (?3, ?4)", ["a", "b"]}
      assert SQLite.in_list("key", [], 1) == {"key IN (NULL)", []}
    end

    test "values go as each driver stores them" do
      id = "4b0c6c8e-5a51-4c9e-9c62-0d5e0b8f9a11"
      assert byte_size(Postgres.dump_id(id)) == 16
      assert SQLite.dump_id(id) == id
      assert SQLite.dump_value(%{"a" => 1}) == ~s({"a":1})
      assert SQLite.dump_value(true) == 1
      assert SQLite.dump_value(~U[2026-10-04 12:00:00Z]) == "2026-10-04T12:00:00Z"
      assert Postgres.dump_value(%{"a" => 1}) == %{"a" => 1}
    end
  end

  describe "SQLite at boot" do
    setup do
      Process.put(:fake_repo_config,
        default_transaction_mode: :immediate,
        journal_mode: :wal,
        busy_timeout: 5_000
      )

      :ok
    end

    test "a Repo configured the way docs/sqlite.md says starts quietly" do
      assert ExUnit.CaptureLog.capture_log(fn -> assert :ok = SQLite.check!(FakeRepo) end) == ""
    end

    test "refuses a Repo that does not begin transactions IMMEDIATE, naming the setting" do
      Process.put(
        :fake_repo_config,
        Keyword.delete(Process.get(:fake_repo_config), :default_transaction_mode)
      )

      error = assert_raise ArgumentError, fn -> SQLite.check!(FakeRepo) end
      assert error.message =~ "default_transaction_mode: :immediate"
    end

    test "refuses a SQLite older than 3.35" do
      Process.put(:fake_version, "3.31.1")
      assert_raise ArgumentError, ~r/3\.35 or newer.*3\.31\.1/, fn -> SQLite.check!(FakeRepo) end
    end

    test "warns, without refusing, about WAL, the busy timeout and auto_vacuum" do
      Process.put(:fake_repo_config, default_transaction_mode: :immediate)
      Process.put(:fake_auto_vacuum, 0)

      log = ExUnit.CaptureLog.capture_log(fn -> assert :ok = SQLite.check!(FakeRepo) end)
      assert log =~ "journal_mode: :wal"
      assert log =~ "busy_timeout"
      assert log =~ "{Atelier, :sqlite_after_connect, []}"
    end

    test "has no prefixes to offer, and says why" do
      assert SQLite.prefix!([]) == nil
      assert_raise ArgumentError, ~r/no schemas/, fn -> SQLite.prefix!(prefix: "atelier") end
      assert Postgres.prefix!(prefix: "atelier") == "atelier"
    end
  end
end

# Running Atelier on SQLite

Atelier keeps its definitions, runs and traces in your database, through your
Repo. That database can be Postgres or SQLite. Nothing in Atelier is configured
for it: Atelier reads the adapter your Repo uses and acts accordingly.

SQLite suits a single-node app — on a Fly volume, a desktop or embedded tool, a
prototype, a test suite that should not need a database server. It is one file
and one writer, and Atelier is built to be correct within that.

## Setting it up

**The adapter** is yours, as `postgrex` is on Postgres:

```elixir
# mix.exs
{:ecto_sqlite3, "~> 0.25"}
```

**The Repo** needs four settings, one of them required:

```elixir
config :my_app, MyApp.Repo,
  database: "priv/my_app.db",
  default_transaction_mode: :immediate,         # required
  journal_mode: :wal,
  busy_timeout: 5_000,
  after_connect: {Atelier, :sqlite_after_connect, []}
```

| Setting | Why |
|---|---|
| `default_transaction_mode: :immediate` | **Required.** A composition claims each node in a transaction that reads the run and then writes the claim. On Postgres a row lock keeps two claims from interleaving. On SQLite the single writer does it, but only if the transaction takes the write lock when it begins. With SQLite's default (`DEFERRED`), two claims can both read before either writes, and one then fails with `SQLITE_BUSY` instead of being told the node is taken. **Atelier refuses to start without this setting.** |
| `journal_mode: :wal` | Readers do not block the writer. The builder reads a great deal while runs and traces are written. |
| `busy_timeout` | A write that finds another one in progress waits rather than failing. Atelier writes from several processes at once — the trace Collector, a fan-out's nodes, the builder, the runner API. |
| `after_connect: {Atelier, :sqlite_after_connect, []}` | Pruning traces gives the disk space back (see "Traces and disk space"). It makes a new, empty database one with `auto_vacuum = INCREMENTAL`, and writes nothing on any other. Not `ecto_sqlite3`'s own `:auto_vacuum` option, which comes after the switch to WAL has written to the file, too late for SQLite to take it. Not `custom_pragmas` either: it sets the pragma on every connection, which writes even when the database has it already, and a write from a connection opening mid-transaction makes another transaction's next write fail with "Database busy". Under a test sandbox, that is a test failing now and then. |

Atelier checks the first at boot and refuses to start without it. It warns at
boot about each of the other three when it is missing.

**SQLite 3.35 or newer.** `exqlite` bundles a newer one by default, so this only
binds a build against a system SQLite. Atelier checks the version at boot and
refuses an older one.

**The migration** is the same one a Postgres host writes:

```elixir
defmodule MyApp.Repo.Migrations.AddAtelier do
  use Ecto.Migration
  def up, do: Atelier.migrate(to: Atelier.current_migration_version())
  def down, do: Atelier.migrate(down_to: 0)
end
```

The tables are `atelier_*` in your database file, and the applied version is
recorded in `atelier_schema`. `:prefix` is refused on SQLite. SQLite has no
schemas, and an attached database is a separate file whose transactions do not
span the main one.

## What is different

**One driver per composition run.** On Postgres, several drivers can work one
composition run at once (`Atelier.Engine`). On SQLite, the promise is one
driver per run. Within that run, a fan-out still claims its nodes from several
processes at once, and every claim is still decided exactly once — the store's
conformance suite runs that race on SQLite. A second driver on the same run
would also be correct, with its writes taking turns, but that is not tested on
SQLite and not promised there.

**One node.** One SQLite file belongs to one machine. Atelier does not support
multi-node SQLite (LiteFS, rqlite). A runner in a sandbox is unaffected: it
reaches your app over the runner API, whatever database is behind it.

**Traces and disk space.** `llm_interaction` events store full requests, so
traces are most of what Atelier writes, and a SQLite file does not shrink when
rows are deleted. With `auto_vacuum` set as above, `Atelier.prune_traces/1` runs
an incremental vacuum after it deletes, which hands the freed pages back. To
turn this on for an existing database, run this once, during a quiet moment
(the vacuum rewrites the file):

```sql
PRAGMA auto_vacuum = INCREMENTAL;
VACUUM;
```

**Backups.** `VACUUM INTO 'backup.db'` makes a consistent copy of a live
database. Litestream streams one continuously.

## Testing a host on SQLite

The Ecto sandbox works with `ecto_sqlite3`. A sandbox test holds SQLite's one
write lock for its whole transaction, so give the test Repo **`pool_size: 1`**:
with more connections, a second one can only wait on the first, and finds the
database busy when a test's owner exits mid-transaction. For the same reason,
tests that write should not run `async: true`. Atelier's own suites
run in full on both databases in CI (`ATELIER_DB=postgres|sqlite`), and
`atelier_examples/hello_agent` runs on SQLite with `ATELIER_DB=sqlite`.

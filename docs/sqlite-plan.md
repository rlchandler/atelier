# Supporting SQLite

*Written against `atelier` `main` after the runner-streaming merge, and
implemented on the `feature/sqlite` branches. The plan is kept as written;
**As built** below records where the implementation went another way. The user
guide is `docs/sqlite.md`.*

## As built

| The plan said | What was built | Why |
|---|---|---|
| Recommended Repo option `auto_vacuum: :incremental` | `custom_pragmas: [auto_vacuum: "INCREMENTAL"]`, and the boot check reads `PRAGMA auto_vacuum` from the database rather than the Repo's config | `exqlite` applies its own `:auto_vacuum` after switching to WAL, which has already written to the file, so SQLite no longer treats it as new and silently ignores the setting. Custom pragmas run first. The suite caught this |
| v26 copies the version out of the Postgres comment | v26 creates the table, and the version is recorded at the end of the migration, as every version is | Same outcome with one less step: the recorded version is the target version either way |
| On SQLite, `atelier_schema` is created by v26 | Created by whatever migration a SQLite database first records, and left in place by v26's `down` | A SQLite database has no comment to fall back on, at any version |
| Phase 1's table, to verify | Confirmed: nulls ordering, the upserts with `inc`, and array columns all work through `ecto_sqlite3`. **Added:** `DISTINCT ON` (the newest tool and middleware contract per name), rewritten as a join to the highest version per name, the same query on both databases | The suite on SQLite found it: 42 of the first 46 failures |
| — | The suites' own Postgres-only SQL (`to_regclass`, `information_schema`, `now() - interval`, a dumped uuid in a raw update) rewritten through the dialect or Ecto. A test that relied on Postgres enforcing a column's length adds the same limit as a trigger on SQLite | So the same tests mean the same thing on both databases |
| — | `migration_lock: false` on the test Repos | A test runs a real v25 → v26 → v25 migration inside its sandbox, and the migrator's lock would hold the connection that test needs |


## Why

Atelier keeps its definitions, runs and traces in the **host's** database
through the host's Repo, and today that database has to be Postgres. A host on
SQLite — a single-node app on a Fly volume, a desktop or embedded tool, a
prototype, a test suite that should not need a Postgres server — cannot install
it.

Goal: a host whose Repo uses `ecto_sqlite3` runs every part of Atelier — the
migrations, the builder, publishing, suites, traces, the runner API — with no
code of its own beyond choosing the adapter. Postgres stays the reference
database, and nothing about a Postgres host changes.

### Decisions settled (2026-10-04)

| Question | Answer | Where it lands |
|---|---|---|
| Several drivers on one composition run, on SQLite | **One driver per run** is what SQLite hosts are told; multi-driver stays a Postgres promise | §3, Testing |
| Where the migration version is recorded | **One table everywhere**: `atelier_schema`, on Postgres too, via migration v26 | §2, Phase 2 |
| Examples defaulting to SQLite | **None**; SQLite is an opt-in mode of `hello_agent` | Testing, Phase 5 |
| Reclaiming space after pruning traces | **Yes**: an incremental vacuum on SQLite | §7, Phase 3 |
| How long the pre-v26 comment fallback stays | **Until the first Hex release**: removed when 0.1.0 ships | §2 |
| A SQLite Repo without `default_transaction_mode: :immediate` | **Refuse to start**, naming the setting | §3 |
| When CI runs SQLite | **Every PR** and every push to `main` | Testing, Phase 5 |
| Supported SQLite | **3.35 or newer**, through `ecto_sqlite3 ~> 0.25` | §9 |

**Out of scope:** multi-node SQLite (LiteFS, rqlite) and SQLite *as a runner's*
store — a runner in a sandbox still talks to the host over the runner API.

## How much is Postgres-specific

Less than the size of the library suggests, because almost everything goes
through Ecto. A search of `atelier`, `atelier_runner` and `atelier_web` for
Postgres-only SQL, functions and features finds these, and nothing else:

| Where | What | SQLite |
|---|---|---|
| `Atelier.Migration.migrated_version/1` | the applied version lives in `COMMENT ON TABLE atelier_agent_versions`, read with `obj_description(to_regclass(…))` | no comments, no `pg_class` |
| `Atelier.Migration.correlation_diff/1` | `information_schema.columns` | `PRAGMA table_info` |
| `Atelier.Migration` `:prefix` option | Postgres schemas | no schemas (only attached databases) |
| `Atelier.Migrations.V1` | `default: fragment("'[]'::jsonb")` on two `:map` columns | no `::jsonb` cast |
| `Atelier.Bundle.Writer` | raw SQL: `$1` placeholders, `= ANY($1)` with an array parameter, uuids dumped to 16-byte binaries for Postgrex | `?` placeholders, no array parameters, uuids stored as text by default |
| `Atelier.Migration.remove_tools/2` | raw `DELETE … WHERE name = $1` | placeholder style |
| `Atelier.Store.Ecto.claim_node/2` | `lock("FOR UPDATE")` on the composition run | `ecto_sqlite3` refuses lock clauses |
| `Atelier.Runs.composition_runs/1` | `asc_nulls_last` / `desc_nulls_last` | to verify; `NULLS LAST` exists since SQLite 3.30 |
| `Atelier.Traces.write_batch/1`, `Atelier.Actors`, `Atelier.Blobs.Database` | `insert_all` with `on_conflict` / `conflict_target`, and `inc:` updates | supported as SQLite `ON CONFLICT … DO UPDATE` — to verify through `ecto_sqlite3` |
| Schemas with `{:array, _}` fields (seven columns) | Postgres arrays | `ecto_sqlite3` stores them as JSON text; none is queried by element, so to verify only |
| `:map` columns | `jsonb` | JSON text; nothing queries inside them |

Everything else is plain Ecto. The plan's Phase 1 confirms this list by running
the whole suite against SQLite rather than trusting the search.

## Design

### 1. A dialect, chosen from the Repo

**`Atelier.Dialect`** (in `atelier`): a small behaviour with two
implementations, `Atelier.Dialect.Postgres` and `Atelier.Dialect.SQLite`, chosen
by the configured Repo's adapter (`repo.__adapter__()`). No new configuration:
a host that switches its Repo switches Atelier.

It owns exactly the differences in the table above, and nothing else calls
adapter-specific SQL:

- `migrated_version(repo, opts)` / `record_version(version, opts)`
- `columns(repo, table, opts)` — for `correlation_diff/1`
- `placeholder(n)` — `$n` or `?`
- `in_list(column, values)` — `= ANY($1)` with one array parameter, or
  `IN (?, ?, …)` with one parameter per value
- `dump_id(uuid)` — a 16-byte binary, or the string, per `ecto_sqlite3`'s
  `binary_id_type`
- `json_default(term)` — `'[]'::jsonb`, or `'[]'`
- `claim_lock/1` — adds `FOR UPDATE` to a query, or leaves it alone (§3)
- `prefix!(opts)` — passes a prefix through, or raises on SQLite with a sentence
  saying why

### 2. Where the migration version lives

**One mechanism on both databases:** a one-row table,
`atelier_schema(version integer not null)`.

- **Migration v26** creates it. On Postgres it copies the version from the
  table comment that versions up to 25 recorded, then stops writing comments.
  On SQLite there is nothing to copy: a SQLite database can only have been
  created by a build that already has v26.
- **`migrated_version/1`** reads `atelier_schema`. While the table does not exist
  — a Postgres database migrated by an older build, before v26 has run — it
  falls back to the comment through `Atelier.Dialect.Postgres`, so the upgrade
  can find its own starting point. That fallback is the only comment-reading
  code left, and it is **removed when the first Hex release (0.1.0) ships**.
  Nothing is published before then, so every database that could need it
  belongs to a host on a git dependency that can run v26 first. The CHANGELOG
  entry for 0.1.0 says so: migrate to v26 before upgrading.
- A missing table *and* a missing comment is version 0, as today.
- `record_version/2` writes the table, inside the migration's transaction, so
  the recorded version cannot disagree with the schema.

Every existing Postgres host runs one more three-line migration
(`Atelier.migrate(to: 26)`), which is how every schema change already reaches
them.

### 3. Claims without `FOR UPDATE`

The engine's guarantee — a node visit is claimed by exactly one driver — rests
on deciding the claim inside one transaction that nobody else can interleave
with. Postgres gets that from the row lock. SQLite gets it more bluntly: only
one write transaction runs at a time, and a transaction begun `IMMEDIATE` holds
the write lock from its first statement, so the read-then-insert in
`claim_node/2` cannot interleave with another claim's.

So on SQLite:

- **One driver per run** is what the docs promise. A single driver still claims
  concurrently — a composition's fan-out runs its ready nodes at once — so the
  claim has to stay correct between processes, and it does, by the mechanism
  below. Two drivers on one run would also be correct, writes simply taking
  turns. But that is not tested or promised on SQLite. Multi-driver remains a
  Postgres guarantee, and `docs/sqlite.md` says so in one sentence;
- `Atelier.Dialect.SQLite.claim_lock/1` adds nothing;
- **the Repo must begin transactions `IMMEDIATE`** —
  `config :my_app, MyApp.Repo, default_transaction_mode: :immediate`. With
  `DEFERRED` (SQLite's default), two claims can both read before either
  writes, and then one fails on the upgrade to a write lock with `SQLITE_BUSY`
  rather than being told `:taken`. **Atelier refuses to start without it**:
  `Atelier.Supervisor`'s init asks `Atelier.Dialect.SQLite` to check the Repo's
  config and raises with the setting named and the line to add, the same way a
  missing `:repo` fails today;
- the store conformance suite's claim race — eight claimants racing for one
  node, exactly one winning — runs against SQLite, because a fan-out within one
  driver relies on it. The two-drivers-on-one-run test is tagged `:postgres`.

### 4. Busy, WAL and the pool

SQLite allows one writer. Atelier writes from several processes at once — the
trace Collector, a composition fan-out, the builder, the runner API — so the
host's Repo needs:

```elixir
config :my_app, MyApp.Repo,
  database: "priv/my_app.db",
  journal_mode: :wal,                    # readers do not block the writer
  busy_timeout: 5_000,                   # wait for the write lock instead of failing
  default_transaction_mode: :immediate,  # §3
  auto_vacuum: :incremental,             # §7 — set before the first table exists
  pool_size: 5
```

`docs/sqlite.md` documents this, and the boot check from §3 also warns when
`journal_mode` is not `:wal` or `busy_timeout` is under a second. The checks
warn rather than refuse, because those two settings tune performance and do not
affect correctness.

The Collector's batches and the claim transactions are short, so a 5-second
busy timeout should not be reached under normal load. Phase 1 measures this
under the existing fan-out and multi-driver tests, which are the heaviest
concurrent writers the suite has.

### 5. The bundle writer

`Atelier.Bundle.Writer` writes in raw SQL so it can run inside a migration
against tables whose columns are not yet the current schema's, so moving it
onto schemas is not an option. It keeps raw SQL, built through the dialect:
placeholders from `placeholder/1`, `IN` lists from `in_list/2`, ids from
`dump_id/1`, and maps JSON-encoded for SQLite (Postgrex takes a map for
`jsonb`; Exqlite needs the text).

### 6. Prefixes

`Atelier.Migration`'s `:prefix` puts Atelier's tables in a Postgres schema. On
SQLite there is no equivalent worth supporting: an attached database is a
different file, with transactions that do not span the main file the way a
schema does. A prefix with a SQLite Repo raises at migration time with that
explanation. Without a prefix, the tables are `atelier_*` in the host's file, as
on Postgres.

### 7. Reclaiming space after pruning

`llm_interaction` events store full requests, so traces are most of what
Atelier writes, and a SQLite file does not shrink when rows are deleted. On
SQLite, `Atelier.prune_traces/1` runs `PRAGMA incremental_vacuum` after it
deletes, returning the freed pages to the filesystem.

That pragma only works on a database with `auto_vacuum = INCREMENTAL`, which has
to be set before the first table is created (or applied later by one full
`VACUUM`). So:

- `docs/sqlite.md` puts `auto_vacuum: :incremental` in the recommended Repo
  configuration (an `ecto_sqlite3` option);
- the boot check warns when it is not set, saying that pruned traces will not
  free disk space and how to fix an existing database (`VACUUM` once);
- on a database without it, `prune_traces/1` deletes as before and skips the
  vacuum rather than failing.

Postgres is unchanged: its autovacuum handles this.

### 8. What the host does

```elixir
# mix.exs — the adapter is the host's, as postgrex is today; SQLite 3.35+ (§9)
{:ecto_sqlite3, "~> 0.25"}

# config
config :my_app, MyApp.Repo,
  database: "priv/my_app.db",
  journal_mode: :wal,
  busy_timeout: 5_000,
  default_transaction_mode: :immediate,
  auto_vacuum: :incremental

config :atelier, repo: MyApp.Repo, pubsub: MyApp.PubSub
```

and the same migration a Postgres host writes:

```elixir
def up, do: Atelier.migrate(to: Atelier.current_migration_version())
```

Nothing else changes. `atelier` does not depend on either adapter. The adapter
is the host's, as `postgrex` is today.

### 9. Supported SQLite

**SQLite 3.35 or newer, through `ecto_sqlite3 ~> 0.25`.** 3.35 covers what the
plan relies on: `ALTER TABLE … DROP COLUMN` (migration `down`s, including
v25's), `NULLS LAST` ordering (3.30), `RETURNING` and `ON CONFLICT … DO UPDATE`
upserts (3.24). Exqlite bundles a newer SQLite than this by default, so the floor
binds only a host that builds against a system SQLite. The boot check reads
`sqlite_version()` and refuses an older one, naming the version found.

## Testing

**The whole suite, twice.** `atelier`'s and `atelier_web`'s test configs choose
the adapter from `ATELIER_DB` (`postgres`, the default, or `sqlite`), and
`Atelier.TestRepo` takes the adapter from it at compile time. Both adapters are
test-only dependencies. CI runs a matrix: **every PR and every push to `main`**
runs the full suite on both. That roughly doubles the Actions minutes for
`atelier` and `atelier_web`, which is the price of finding a SQLite break in
the PR that caused it.

Tests that are about Postgres in particular are tagged `:postgres` and skipped
on SQLite: `:prefix`, the v26 upgrade that copies the version out of the old
comment, and two drivers on one run. Their SQLite counterparts (the prefix
refusal, the incremental vacuum after pruning) are tagged `:sqlite`. Everything else runs on both, and that is the point: it is the
conformance suite for the dialect.

The Ecto sandbox works with `ecto_sqlite3`. Async test files that touch the
database would contend for the single writer, so on SQLite the suite runs with
`max_cases: 1` for database cases. Today only eight test files are async, and
none of them write.

**The concurrency proofs that apply** — `Atelier.Test.StoreConformance`'s claim
race, the engine's fan-out tests, and the HTTP conformance suite in
`atelier_web` — run unchanged on SQLite. If they pass there, a single driver's
fan-out is correct on SQLite. The two-driver test stays Postgres-only, matching
what the docs promise.

**An example host.** The examples stay on Postgres by default. `hello_agent`
gains an opt-in `ATELIER_DB=sqlite` mode — `mix setup` then creates
`priv/hello_agent.db` — documented in its README, and CI's example matrix runs
it both ways. That is what a host copying the example will actually follow.

## Phases

1. **Spike: find out what breaks.** Add `ecto_sqlite3` as a test dependency,
   point `TestRepo` at it, and run the suite. Every failure is either a row of
   the table above or a row to add to it. Measure `SQLITE_BUSY` under the
   fan-out and multi-driver tests with WAL and a 5 s busy timeout. *Done when*
   the table is the complete list, with each row confirmed or struck.
2. **The dialect and v26.** `Atelier.Dialect` and both implementations; route
   `Migration` (columns, prefix, `remove_tools`), `V1`'s JSON defaults, the
   bundle writer and the claim lock through it. Migration v26: the
   `atelier_schema` table on both databases, the version copied out of the
   Postgres comment, `migrated_version/1` reading the table with the comment as
   its pre-v26 fallback. Hosts and the examples gain their `to: 26` migration.
   Apart from that, Postgres behaviour stays the same; the existing suite on
   Postgres checks it, plus an upgrade test from a v25 database.
3. **Whatever the spike found beyond the table**, for example nulls ordering if
   `ecto_sqlite3` refuses it (fall back to ordering by `is_nil(x)` first), or an
   `on_conflict` form it does not translate. Plus the incremental vacuum after
   pruning (§7).
4. **The boot check** (§3, §4, §7, §9) — refusing to start without
   `IMMEDIATE` transactions or below SQLite 3.35, warning about WAL, busy
   timeout and `auto_vacuum` — and `docs/sqlite.md`: configuration, the
   single-writer model, one driver per run, what a prefix means, reclaiming
   space, backups (`VACUUM INTO` or Litestream), and the limits — one node, one
   writer.
5. **CI matrix** in `atelier` and `atelier_web` (`ATELIER_DB=postgres|sqlite`)
   on every PR and push to `main`, and `hello_agent`'s opt-in SQLite mode in
   the examples' CI.
6. **Docs**: README install section ("Postgres or SQLite"), the config table,
   CHANGELOG, onboarding.

`atelier_runner`, `atelier_spec` and the adapters do not change: none of them
touches a database. `atelier_web` changes only its test config and CI.

## Open questions

None outstanding; every decision is in the table at the top.

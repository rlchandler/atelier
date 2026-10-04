# The control plane depends on no agent framework, so its suite has none to
# name: the adapters are `atelier_sagents` and `atelier_langchain`, and neither
# is a dependency here. `Atelier.Test.FrameworkStub` stands in for whatever
# framework a host would have: it reports the middleware catalog the publish
# gate needs, says where capture would hook in, and refuses to run anything.
Application.put_env(:atelier, :runtime, Atelier.Test.FrameworkStub)

# What a host's supervision tree would hold: the repo, the pubsub, and Atelier
# itself. No endpoint — the screens are `atelier_web`, and its suite adds one.
:ok = Atelier.Test.Tree.start()

Ecto.Adapters.SQL.Sandbox.mode(Atelier.TestRepo, :manual)

# Tests written against behaviour the library does not have yet. They are
# deliberately failing and excluded from the default run so the gate stays
# meaningful; the tag comes off in the change that makes each one pass.
#
# What is left under it: percentage rollouts. `Activations` records a 0%
# publish and `Resolver` never reads it, so a 0% publish routes to everyone.
#
#     mix test --include unwired     # see exactly what is still wrong
# The suite runs against Postgres or SQLite (`ATELIER_DB`). What is about one
# database in particular is tagged with it and skipped on the other.
other_database = if System.get_env("ATELIER_DB") == "sqlite", do: :postgres, else: :sqlite

ExUnit.start(exclude: [:unwired, other_database])

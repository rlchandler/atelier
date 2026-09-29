# Each package's suite says which framework its host has, because they share a
# node: `mix test` at the umbrella root runs all four in one BEAM, so whichever
# ran last would otherwise decide for everybody.
# The screens drive real runs, so the suite needs a real adapter behind them.
Application.put_env(:atelier, :runtime, Atelier.Runtime.Sagents)

# The builder's suite adds the endpoint its screens are served from. The repo,
# the pubsub and the seed are `atelier`'s — the rows a host would have.
:ok = Atelier.Test.Tree.start([Atelier.TestEndpoint])

Ecto.Adapters.SQL.Sandbox.mode(Atelier.TestRepo, :manual)

ExUnit.start()

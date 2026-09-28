# The library's suite stands up what a host's supervision tree would: the
# repo, the pubsub, Atelier itself, and an endpoint with the builder mounted.
{:ok, _} =
  Supervisor.start_link(
    [
      Atelier.TestRepo,
      {Phoenix.PubSub, name: Atelier.TestPubSub},
      Atelier,
      Atelier.TestEndpoint
    ],
    strategy: :one_for_one,
    name: Atelier.TestSupervisor
  )

Ecto.Adapters.SQL.Sandbox.mode(Atelier.TestRepo, :manual)

# Tests written against behaviour the library does not have yet. They are
# deliberately failing and excluded from the default run so the gate stays
# meaningful; the tag comes off in the change that makes each one pass.
#
# What is left under it: percentage rollouts. `Activations` records a 0%
# publish and `Resolver` never reads it, so a 0% publish routes to everyone.
# The three that asserted the chain runner's gate and ordering bugs are gone —
# the runner they described was deleted, and `test/atelier/engine_test.exs`
# asserts the same three behaviours against the engine instead.
#
#     mix test --include unwired     # see exactly what is still wrong
ExUnit.start(exclude: [:unwired])

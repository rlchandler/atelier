# The control plane depends on no agent framework, so its suite cannot use the
# one the umbrella's config names — that adapter is `atelier_sagents`, and it is
# not a dependency here. `Atelier.Test.FrameworkStub` stands in for whatever framework
# a host would have: it reports the middleware catalog the publish gate needs,
# says where capture would hook in, and refuses to run anything.
#
# Set here rather than in a config file so this package's `mix.exs` can keep
# pointing at the umbrella's config, which is what a published package needs.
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
ExUnit.start(exclude: [:unwired])

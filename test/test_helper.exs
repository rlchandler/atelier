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

# Tests written against behaviour the engine rewrite will deliver, not against
# what the code does today. They are deliberately failing and excluded from the
# default run so the gate stays meaningful; phase 2 fixes the behaviour and
# removes the tags.
#
#     mix test --include phase2     # see exactly what is still wrong
ExUnit.start(exclude: [:phase2])

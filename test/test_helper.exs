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
ExUnit.start()

defmodule HelloAgent.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Atelier goes after the repo and the pubsub it was configured with: it
    # starts the process that drops a cached definition when one is published.
    children = [
      HelloAgent.Repo,
      {Phoenix.PubSub, name: HelloAgent.PubSub},
      Atelier,
      # The host's own record of story requests, which the chain driver reads.
      HelloAgent.Stories,
      HelloAgentWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: HelloAgent.Supervisor)
  end
end

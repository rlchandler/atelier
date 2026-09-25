defmodule HelloAgent.Repo do
  use Ecto.Repo, otp_app: :hello_agent, adapter: Ecto.Adapters.Postgres
end

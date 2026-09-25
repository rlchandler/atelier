import Config

config :hello_agent, HelloAgent.Repo,
  database: "hello_agent_test#{System.get_env("MIX_TEST_PARTITION")}",
  hostname: "localhost",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 5

config :hello_agent, HelloAgentWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4402],
  secret_key_base: "hello-agent-test-only-secret-key-base-that-is-at-least-64-bytes-long-ok",
  server: false

config :atelier, allow_self_approval: true

config :logger, level: :warning

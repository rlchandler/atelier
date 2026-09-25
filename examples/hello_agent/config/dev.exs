import Config

config :hello_agent, HelloAgent.Repo,
  database: "hello_agent_dev",
  hostname: "localhost",
  pool_size: 5

config :hello_agent, HelloAgentWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT") || "4401")],
  check_origin: false,
  debug_errors: true,
  secret_key_base: "hello-agent-dev-only-secret-key-base-that-is-at-least-64-bytes-long-ok",
  watchers: [esbuild: {Esbuild, :install_and_run, [:hello_agent, ~w(--sourcemap=inline --watch)]}]

# One developer, driving a change end to end: approve your own request. Never
# in a deployed environment — the review gate is the point.
config :atelier, allow_self_approval: true

# Record traces, so a run made with `mix hello` shows up under the agent.
config :atelier, capture: true

config :logger, level: :info

# Local credentials, kept out of the repository. Optional: without the file
# the providers read their keys from the environment.
if File.exists?(Path.expand("dev_local.exs", __DIR__)), do: import_config("dev_local.exs")

import Config

if config_env() == :prod do
  config :hello_agent, HelloAgentWeb.Endpoint,
    server: true,
    http: [port: String.to_integer(System.get_env("PORT") || "4401")],
    secret_key_base:
      System.get_env("SECRET_KEY_BASE") ||
        raise("SECRET_KEY_BASE is missing; generate one with `mix phx.gen.secret`")
end

# Postgres credentials, the way libpq reads them: PGUSER and PGPASSWORD, falling
# back to the local user, which is what a Homebrew or Postgres.app install
# expects. A URL wins over both.
if url = System.get_env("DATABASE_URL") do
  config :hello_agent, HelloAgent.Repo, url: url
else
  config :hello_agent, HelloAgent.Repo,
    username: System.get_env("PGUSER") || System.get_env("USER") || "postgres",
    password: System.get_env("PGPASSWORD", "")
end

import Config

config :hello_agent, ecto_repos: [HelloAgent.Repo]

config :hello_agent, HelloAgentWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [html: HelloAgentWeb.ErrorHTML], layout: false],
  pubsub_server: HelloAgent.PubSub,
  live_view: [signing_salt: "hello-agent"]

# The builder's pages load this app's LiveView client, built by esbuild from
# `assets/js/app.js`. The client has to match this app's phoenix_live_view, so
# the library does not ship one.
config :esbuild,
  version: "0.25.4",
  hello_agent: [
    args: ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Everything Atelier needs, in one block. The tools list is the registry: a
# module implementing `Atelier.Tool` exists as a tool by being listed here.
config :atelier,
  repo: HelloAgent.Repo,
  pubsub: HelloAgent.PubSub,
  runtime: Atelier.Runtime.Sagents,
  providers: [
    # OpenAI-compatible at x.ai. The key comes from the environment, or from
    # config/dev_local.exs in development — see config/dev.exs.
    grok: [
      module: LangChain.ChatModels.ChatOpenAI,
      api_key: {:system, "GROK_API_KEY"},
      endpoint: "https://api.x.ai/v1/chat/completions"
    ],
    anthropic: [
      module: LangChain.ChatModels.ChatAnthropic,
      api_key: {:system, "ANTHROPIC_API_KEY"}
    ],
    # A local model, if you would rather not spend: change the agent's provider
    # in the migration and run `ollama pull llama3.2` first.
    ollama: [module: LangChain.ChatModels.ChatOllamaAI]
  ],
  tools: [HelloAgent.Tools.Clock],
  # Where the builder's layout finds the client bundle, resolved through the
  # endpoint so a digested path works in production.
  endpoint: HelloAgentWeb.Endpoint,
  live_socket_js: "/assets/js/app.js"

import_config "#{config_env()}.exs"

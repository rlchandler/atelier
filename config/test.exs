import Config

# The library's own suite, against a database and a bare endpoint — what a
# host has, so the tests here are the tests a host would otherwise carry.
#
# Postgres credentials the way libpq reads them: PGUSER and PGPASSWORD,
# falling back to the local user, or a gitignored config/test_local.exs.
config :atelier, Atelier.TestRepo,
  username: System.get_env("PGUSER") || System.get_env("USER") || "postgres",
  password: System.get_env("PGPASSWORD", ""),
  hostname: System.get_env("PGHOST", "localhost"),
  database: "atelier_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # The migrations live with the test support, not in priv/, which ships.
  priv: "test/support/repo"

config :atelier, ecto_repos: [Atelier.TestRepo]

config :atelier, Atelier.TestEndpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  http: [ip: {127, 0, 0, 1}, port: 4003],
  secret_key_base: "atelier-test-only-secret-key-base-that-is-at-least-64-bytes-long-ok",
  render_errors: [formats: [html: Atelier.TestErrorHTML], layout: false],
  pubsub_server: Atelier.TestPubSub,
  live_view: [signing_salt: "atelier-test"],
  server: false

# What a host configures, for the host the suite pretends to be.
config :atelier,
  repo: Atelier.TestRepo,
  pubsub: Atelier.TestPubSub,
  endpoint: Atelier.TestEndpoint,
  live_socket_js: "/assets/js/app.js",
  runtime: Atelier.Runtime.Sagents,
  providers: [
    grok: [
      module: LangChain.ChatModels.ChatOpenAI,
      api_key: {:system, "ATELIER_TEST_GROK_KEY"},
      endpoint: "https://api.x.ai/v1/chat/completions"
    ],
    anthropic: [
      module: LangChain.ChatModels.ChatAnthropic,
      api_key: {:system, "ATELIER_TEST_ANTHROPIC_KEY"}
    ],
    ollama: [module: LangChain.ChatModels.ChatOllamaAI]
  ],
  tools: [
    Atelier.Test.Tools.CodeScan,
    Atelier.Test.Tools.WriteTerraformFile,
    Atelier.Test.Tools.RunInfracost,
    Atelier.Test.Tools.RunOpentofu
  ],
  middleware: [
    OnboardingStructured: [
      module: Atelier.Test.Middleware.OnboardingStructured,
      description: "Reads the model's structured output and records the extracted field.",
      mutates_state: false,
      options: [
        %{"name" => "conversation_id", "type" => "string", "required" => true},
        %{"name" => "field", "type" => "string", "required" => true}
      ]
    ]
  ],
  assistant: [provider: "grok", model: "grok-4.3", temperature: 0.2],
  capture: false,
  sample_rate: 1.0,
  redact: true,
  retention_days: 7,
  correlation: [
    account_id: [type: :binary_id, label: "Account", filter: true, index: true],
    conversation_id: [type: :binary_id, label: "Conversation", filter: true, index: true],
    project_id: [type: :binary_id, label: "Project", filter: true],
    run_id: [type: :binary_id, label: "Run", filter: true, index: true],
    oban_job_id: [
      type: :integer,
      column_type: :bigint,
      label: "Job",
      filter: true,
      index: [where: "oban_job_id IS NOT NULL"]
    ]
  ]

config :phoenix, :plug_init_mode, :runtime
config :logger, level: :warning

if File.exists?(Path.expand("test_local.exs", __DIR__)), do: import_config("test_local.exs")

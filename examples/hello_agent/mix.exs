defmodule HelloAgent.MixProject do
  use Mix.Project

  def project do
    [
      app: :hello_agent,
      version: "0.1.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      elixirc_options: [warnings_as_errors: true],
      deps: deps(),
      aliases: aliases()
    ]
  end

  def application do
    [
      mod: {HelloAgent.Application, []},
      extra_applications: [:logger]
    ]
  end

  # Atelier, a database to keep the agents in, the framework that runs them,
  # and enough of Phoenix to put the builder's screens on a port.
  defp deps do
    [
      {:atelier, path: "../.."},
      {:ecto_sql, "~> 3.10"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:sagents, "~> 0.7.0"},
      {:langchain, "~> 0.4"},
      # The web layer. The builder's screens are LiveViews mounted in this
      # app's router, served by this app's endpoint, driven by this app's
      # LiveView client bundle — which is what esbuild is here to build.
      {:phoenix, "~> 1.7"},
      {:phoenix_html, "~> 4.0"},
      {:phoenix_live_view, "~> 1.0"},
      {:bandit, "~> 1.0"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      # LiveView tests parse rendered HTML with it.
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      "assets.setup": ["esbuild.install --if-missing"],
      "assets.build": ["esbuild hello_agent"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]
    ]
  end
end

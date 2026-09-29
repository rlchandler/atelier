defmodule AtelierWeb.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @description "The builder: the screens where a prompt is edited, tested, " <>
                 "reviewed and published, mounted into a host's own router."

  def project do
    [
      app: :atelier_web,
      version: @version,
      elixir: "~> 1.15",
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [warnings_as_errors: true],
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description: @description,
      package: package(),
      name: "Atelier.Web"
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  # The database, the seed and the stub tools these screens are tested against
  # belong to `atelier`, which compiles them into its own build in the test
  # environment — so this suite gets them from the dependency rather than
  # compiling a second copy. Two copies of a seed drift, and the drift shows up
  # as a screen test that passes against data no host has.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      test: [
        "ecto.create --quiet -r Atelier.TestRepo",
        "ecto.migrate --quiet -r Atelier.TestRepo",
        "test"
      ]
    ]
  end

  #   atelier            — everything the screens read and write
  #   phoenix            — the router macro, the controllers
  #   phoenix_live_view  — the screens themselves
  #
  # A host that wants the control plane and not the builder depends on
  # `atelier` and never sees any of this.
  defp deps do
    [
      {:atelier, in_umbrella: true},
      {:phoenix, "~> 1.7"},
      {:phoenix_live_view, "~> 1.0"},

      # The suite serves pages the way a host does, and parses them. Neither
      # reaches a host: a host brings its own server and its own parser.
      {:postgrex, ">= 0.0.0", only: :test},
      {:bandit, "~> 1.0", only: :test},
      {:lazy_html, ">= 0.1.0", only: :test},

      # The screens run agents through a runtime; the shipped one is the
      # adapter, and the suite needs a real one to exercise a run end to end.
      {:atelier_sagents, in_umbrella: true, only: :test}
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/example/atelier"},
      files: ~w(lib mix.exs LICENSE)
    ]
  end
end

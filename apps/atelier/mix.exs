defmodule Atelier.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @description "The control plane for versioned agents: edit a prompt, test it, " <>
                 "review the change, publish it without a deploy, and roll it back."

  def project do
    [
      app: :atelier,
      version: @version,
      elixir: "~> 1.15",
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
      name: "Atelier"
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  # The test support — a repo, the seed, stub tools — compiles only for the
  # library's own suite. A host never sees it. The two side packages compile
  # this same directory, because the database and the seed they test against
  # are this app's.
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

  # Every dependency here is one a consumer inherits, so each is argued for
  # when the code that needs it lands rather than pre-emptively.
  #
  #   atelier_spec       — the values and ports this app persists and dispatches
  #   ecto_sql           — the schemas, and the migration module the host calls
  #   phoenix_pubsub     — cache invalidation when a version is published
  #   plug_crypto        — encrypting a stored environment key, and comparing
  #                        an inbound one without leaking its length
  #   req                — the client half of environment transfer
  #
  # No Phoenix and no agent framework. Those are `atelier_web` and
  # `atelier_sagents`, and a host that wants neither pays for neither.
  #
  # `ecto_sql` brings a Repo adapter's worth of surface but no adapter: the
  # host supplies the repo, so postgrex (or whatever) is theirs, not ours.
  defp deps do
    [
      {:atelier_spec, in_umbrella: true},
      {:ecto_sql, "~> 3.10"},
      {:jason, "~> 1.4"},
      {:phoenix_pubsub, "~> 2.1"},
      {:plug_crypto, "~> 2.0"},
      {:req, "~> 0.5"},

      # The suite runs against a database, the way a host does. Neither reaches
      # a host: a host brings its own adapter.
      {:postgrex, ">= 0.0.0", only: :test}
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/example/atelier"},
      files: ~w(lib priv mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end
end

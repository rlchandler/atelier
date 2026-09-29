defmodule AtelierSpec.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @description "What an agent definition is, in a way no framework owns: the " <>
                 "values, the patterns, the wire format, and the ports."

  def project do
    [
      app: :atelier_spec,
      version: @version,
      elixir: "~> 1.15",
      elixirc_options: [warnings_as_errors: true],
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: @description,
      package: package(),
      name: "Atelier.Spec"
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  # One dependency, and it is the wire format's. No Ecto, no Phoenix, no agent
  # framework: an adapter has to be able to read what a definition is without
  # taking a database with it, and this is the package that makes that true.
  defp deps do
    [{:jason, "~> 1.4"}]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/example/atelier"},
      files: ~w(lib mix.exs LICENSE)
    ]
  end
end

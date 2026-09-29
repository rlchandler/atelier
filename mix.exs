defmodule Atelier.Umbrella.MixProject do
  use Mix.Project

  @moduledoc """
  One repository, four packages.
  """

  def project do
    [
      apps_path: "apps",
      version: "0.1.0-dev",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      name: "Atelier",
      docs: docs()
    ]
  end

  def cli do
    [preferred_envs: [precommit: :test, docs: :dev]]
  end

  # Only what the umbrella itself needs. Every real dependency belongs to the
  # app that uses it, which is the point of the split: `atelier` must not
  # inherit Phoenix because `atelier_web` needs it.
  defp deps do
    [
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  # The database is one database for every app's suite — `atelier` owns the
  # repo, and the two side packages test against the same rows a host would.
  # Named explicitly with `-r` because `:ecto_repos` is scoped to one app and
  # three of the four do not have any.
  defp aliases do
    [
      setup: ["deps.get", "ecto.create --quiet -r Atelier.TestRepo"],
      test: [
        "ecto.create --quiet -r Atelier.TestRepo",
        "ecto.migrate --quiet -r Atelier.TestRepo",
        "test"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test"
      ]
    ]
  end

  # One doc set for the whole product, because a host reads it as one library.
  #
  # The filter is a closure, so it can ask `Atelier.API` once the apps are
  # loaded. The groups cannot be: ExDoc matches a module against an atom, a
  # string or a regex, and its function form is handed the module's metadata
  # without the module — so a group cannot be decided by asking anything. They
  # are written out here, and `Atelier.BoundaryTest` reads this config back and
  # fails the build if the two disagree about what is published or which group a
  # port belongs in.
  defp docs do
    [
      main: "readme",
      extras: [
        "README.md",
        "docs/compositions.md",
        "docs/trace-format-review.md",
        "apps/atelier/CHANGELOG.md"
      ],
      output: if(internal_docs?(), do: "doc/internal", else: "doc"),
      filter_modules: fn module, _metadata ->
        internal_docs?() or
          (Code.ensure_loaded?(Atelier.API) and Atelier.API.documented?(module))
      end,
      groups_for_modules: groups_for_modules()
    ]
  end

  # The groups are a literal, read from one file that the boundary test reads
  # too — see `config/doc_groups.exs` for why neither can ask the other.
  defp groups_for_modules do
    {groups, _bindings} = Code.eval_file("config/doc_groups.exs", __DIR__)
    groups
  end

  defp internal_docs?, do: System.get_env("ATELIER_INTERNAL_DOCS") == "1"
end

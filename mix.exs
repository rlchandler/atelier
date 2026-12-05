defmodule Atelier.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @source_url "https://github.com/rlchandler/atelier"
  @description "The control plane for versioned agents: edit a prompt, test it, " <>
                 "review the change, publish it without a deploy, and roll it back."

  def project do
    [
      app: :atelier,
      version: @version,
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [warnings_as_errors: true],
      # The suite runs against Postgres or SQLite (`ATELIER_DB`), and the test
      # repo's adapter is chosen at compile time — so each database gets its own
      # build, and switching between them never runs a stale one.
      build_path: build_path(),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description: @description,
      package: package(),
      docs: docs(),
      name: "Atelier",
      source_url: @source_url
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  def cli do
    [preferred_envs: [precommit: :test, docs: :dev]]
  end

  # The repo this suite runs against, and its migration. Small, because the kit
  # the other repositories also need — the seed, the stub runtime, the stub
  # tools, the cases — moved into `lib/atelier/test/` and ships. A sibling
  # cannot compile another repository's `test/support`, and a second copy of a
  # seed drifts; shipping it is what makes one seed possible across five repos.
  defp build_path do
    case System.get_env("ATELIER_DB") do
      "sqlite" -> "_build/sqlite"
      _ -> "_build"
    end
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      setup: ["deps.get", "ecto.create --quiet -r Atelier.TestRepo"],
      test: [
        "ecto.create --quiet -r Atelier.TestRepo",
        "ecto.migrate --quiet -r Atelier.TestRepo",
        "test"
      ],
      # `format --check-formatted`, not `format`: a check that silently
      # rewrites your files and then passes is not a check, and this alias is
      # what CI runs.
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format --check-formatted",
        "test"
      ]
    ]
  end

  # Every dependency here is one a consumer inherits, so each is argued for
  # when the code that needs it lands rather than pre-emptively.
  #
  #   atelier_spec       — the values and ports this app persists and dispatches
  #   atelier_runner     — the run path: resolver, engine, runs, suites, capture.
  #                        This package is its database (`Atelier.Store.Ecto`)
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
      sibling(:atelier_spec),
      sibling(:atelier_runner),
      {:ecto_sql, "~> 3.10"},
      {:jason, "~> 1.4"},
      {:phoenix_pubsub, "~> 2.1"},
      {:plug_crypto, "~> 2.0"},
      {:req, "~> 0.5"},

      # The suite runs against a database, the way a host does. Neither reaches
      # a host: a host brings its own adapter.
      {:postgrex, ">= 0.0.0", only: :test},
      {:ecto_sqlite3, "~> 0.25", only: :test},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  # The packages of this library depend on each other, and they are separate
  # repositories now, so a sibling has to be named rather than inherited.
  #
  # Three forms, one variable:
  #
  #   ATELIER_DEPS=hex    a version requirement — the only form Hex publishes,
  #                       and what `mix hex.publish` has to be run with
  #   ATELIER_DEPS=path   the checkout beside this one, for working on two
  #                       packages at once
  #   unset               git, which is what works before the first release
  #
  # The umbrella could not be published at all: Hex drops a sibling from the
  # tarball with a notice rather than an error, so `atelier` would have shipped
  # without `atelier_spec` and failed at the consumer's compile. That is the
  # problem this split exists to solve, and `ATELIER_DEPS=hex mix hex.build` is
  # what shows it is solved — the sibling appears under the package's
  # dependencies instead of under the excluded list.
  defp sibling(app, opts \\ []) do
    case System.get_env("ATELIER_DEPS") do
      "hex" -> {app, "~> #{@version}", opts}
      "path" -> {app, [path: "../#{app}", override: true] ++ opts}
      _ -> {app, [github: "rlchandler/#{app}", override: true] ++ opts}
    end
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  # This package's doc set: the control plane, its ports, and the test kit.
  #
  # One set per repository, because five repositories cannot build one. The
  # cross-package reading order the umbrella gave a reader now lives in the
  # README, which links out — see `docs/onboarding.md`.
  #
  # `filter_modules` asks `Atelier.API`, which is this package's and is still
  # the one list that decides what a host may name. The groups below are checked
  # against it by `Atelier.BoundaryTest`: a published module in no group, or a
  # grouped module the API does not publish, fails the build.
  defp docs do
    [
      main: "readme",
      extras:
        ["README.md", "docs/compositions.md", "docs/trace-format-review.md", "CHANGELOG.md"] ++
          internal_extras(),
      # The README's screenshots, at the same relative path as on GitHub.
      assets: %{"docs/images" => "docs/images"},
      output: if(internal_docs?(), do: "doc/internal", else: "doc"),
      filter_modules: fn module, _metadata ->
        internal_docs?() or
          (Code.ensure_loaded?(Atelier.API) and Atelier.API.documented?(module))
      end,
      groups_for_modules: groups_for_modules()
    ]
  end

  # Public so the boundary test can read the same list `mix docs` does. ExDoc
  # cannot decide a group by calling anything — it matches a module against an
  # atom, a string or a regex, and its function form is handed the metadata
  # without the module — so this is a literal either way.
  #
  # Ordered as somebody arriving meets them: what you call, what you have to
  # write before it works, the values that cross between you, what comes back,
  # and how you test the result.
  @doc false
  def groups_for_modules do
    [
      {"Start here", [Atelier]},
      {"Installing it", [Atelier.Migration]},
      {"Where the database is", [Atelier.Store.Ecto, Atelier.Blobs, Atelier.Blobs.Database]},
      {"Ports you may implement",
       [
         Atelier.Runtime,
         Atelier.Tools.Registry,
         Atelier.Middleware.Registry,
         Atelier.Context.Registry,
         Atelier.Engine.Host,
         Atelier.Engine.Driver,
         Atelier.Correlation.Links,
         Atelier.Files,
         Atelier.RunnerKeys.Verifier,
         Atelier.Assistant.Surface
       ]},
      {"Values you hold", [Atelier.Subject]},
      {"Records you receive",
       [
         Atelier.Schema.Agent,
         Atelier.Schema.Version,
         Atelier.Schema.Composition,
         Atelier.Schema.CompositionVersion,
         Atelier.Schema.Run,
         Atelier.Schema.ChangeRequest,
         Atelier.Schema.Trace,
         Atelier.Schema.TraceEvent
       ]},
      {"Mix tasks",
       [
         Mix.Tasks.Atelier.Test,
         Mix.Tasks.Atelier.Snapshot,
         Mix.Tasks.Atelier.Import,
         Mix.Tasks.Atelier.Push,
         Mix.Tasks.Atelier.Pull
       ]},
      {"Testing", [Atelier.Test, Atelier.Test.Suite, Atelier.Test.RuntimeConformance]},
      {"Observability and introspection",
       [Atelier.Correlation.Ambient, Atelier.Traces.Capture, Atelier.API]}
    ]
  end

  # `docs/onboarding.md` is a map of the internals — every context, what it owns,
  # where to start reading. It belongs in the set that shows the internals, and
  # in the published set it would be a page of links to modules nobody can open.
  defp internal_extras, do: if(internal_docs?(), do: ["docs/onboarding.md"], else: [])

  defp internal_docs?, do: System.get_env("ATELIER_INTERNAL_DOCS") == "1"
end

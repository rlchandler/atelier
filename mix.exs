defmodule Atelier.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @description "Versioned agent definitions for Sagents: edit a prompt, test it, " <>
                 "review the change, publish it without a deploy, and roll it back."

  def project do
    [
      app: :atelier,
      version: @version,
      elixir: "~> 1.15",
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [warnings_as_errors: true],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description: @description,
      package: package(),
      docs: docs(),
      name: "Atelier",
      source_url: "https://github.com/example/atelier"
    ]
  end

  def cli do
    [preferred_envs: [precommit: :test]]
  end

  def application do
    [extra_applications: [:logger]]
  end

  # The test support — a repo, an endpoint, the seed, stub tools — compiles
  # only for the library's own suite. A host never sees it.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  # The check before a push. There is no CI: this, on the developer's
  # machine, is where the library is proved, and the host runs its own
  # `mix precommit` against a tagged library afterwards.
  defp aliases do
    [
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test"
      ]
    ]
  end

  # Every dependency here is one a consumer inherits, so each is argued for when
  # the code that needs it lands rather than pre-emptively.
  #
  #   ecto_sql           — the schemas, and the migration module the host calls
  #   jason              — the definition wire format and its canonical hash
  #   phoenix_pubsub     — cache invalidation when a version is published
  #   phoenix_live_view  — the builder's own screens, mounted by a router macro
  #   req                — the client half of environment transfer
  #
  # `ecto_sql` brings a Repo adapter's worth of surface but no adapter: the host
  # supplies the repo, so postgrex (or whatever) is theirs, not ours.
  #
  # The version bounds are wide on purpose. This is a library, so a narrow pin
  # is not caution — it is a compatibility problem inflicted on every consumer
  # who happens to be a minor version ahead of us.
  defp deps do
    [
      {:ecto_sql, "~> 3.10"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.7"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:req, "~> 0.5"},

      # Optional: the shipped runtime adapter builds and runs a Sagents agent so
      # a consumer does not have to. Without it the package still compiles and
      # still serves definitions, versions and review — it just cannot run one.
      {:sagents, "~> 0.7.0", optional: true},
      {:langchain, "~> 0.4", optional: true},

      # Docs only. `mix docs` publishes the public API and `mix docs.internal`
      # publishes everything; both need it, neither ships it.
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},

      # The library's own suite runs against a database and a bare endpoint,
      # the way a host does. None of these reach a host: a host brings its
      # own adapter, server and HTML parser.
      {:postgrex, ">= 0.0.0", only: :test},
      {:bandit, "~> 1.0", only: :test},
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/example/atelier"},
      # `priv` ships because a consumer's migrations and layout live there. The
      # host's own exported definitions do not belong in the package — those are
      # theirs.
      files: ~w(lib priv mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  # `mix docs` publishes the public API; `mix docs.internal` publishes everything
  # into its own directory. Same source, same moduledocs — the only difference is
  # this filter, which is why no module in this library carries `@moduledoc
  # false`: that would exclude it from *both* sets, permanently.
  defp internal_docs?, do: System.get_env("ATELIER_INTERNAL_DOCS") == "1"

  defp docs do
    if internal_docs?() do
      [main: "readme", extras: ["README.md", "CHANGELOG.md"], output: "doc/internal"]
    else
      public_docs()
    end
  end

  defp public_docs do
    [
      main: "readme",
      # `docs/chains.md` is published because the README links to it and
      # because chains are the part of this library least guessable from the
      # module list.
      extras: ["README.md", "docs/chains.md", "CHANGELOG.md"],
      # One list, in Atelier.API, drives both what gets published and what
      # the boundary test enforces — so the API cannot be documented as one
      # thing and enforced as another. Resolved inside the closure because
      # `project/0` is evaluated before the app is compiled; `mix docs` runs
      # this after.
      filter_modules: fn module, _metadata ->
        Code.ensure_loaded?(Atelier.API) and Atelier.API.documented?(module)
      end,
      # Ordered as somebody arriving meets them: what you call, what you have
      # to build before it works, what you may build after, the values that
      # cross between you, and how you test the result.
      groups_for_modules: [
        "Start here": [Atelier],
        "Installing it": [
          Atelier.Providers,
          Atelier.Migration,
          Atelier.Router,
          Atelier.Runtime.Sagents,
          Atelier.Migration.ChainBuilder
        ],
        "What you write": [Atelier.Tool],
        "Adapters you may implement": [
          Atelier.Runtime,
          Atelier.Tools.Registry,
          Atelier.Middleware.Registry,
          Atelier.Context.Registry,
          Atelier.Chains.Host,
          Atelier.Chains.Driver,
          Atelier.Files,
          Atelier.Correlation.Links,
          Atelier.Assistant.Surface,
          Atelier.Traces.Capture
        ],
        "Values you hold": [Atelier.Definition, Atelier.Actor, Atelier.Subject],
        # Handed to you by the functions above. Readable so a return type can be
        # clicked; not in `public_modules/0`, so naming one still fails the
        # boundary test.
        "Records you receive": [
          Atelier.Schema.Agent,
          Atelier.Schema.Version,
          Atelier.Schema.Chain,
          Atelier.Schema.ChainVersion,
          Atelier.Schema.Run,
          Atelier.Schema.ChangeRequest,
          Atelier.Schema.Trace,
          Atelier.Schema.TraceEvent,
          Atelier.Definition.ContextVariable
        ],
        "Mix tasks": [
          Mix.Tasks.Atelier.Test,
          Mix.Tasks.Atelier.Snapshot,
          Mix.Tasks.Atelier.Import,
          Mix.Tasks.Atelier.Push,
          Mix.Tasks.Atelier.Pull
        ],
        Testing: [Atelier.Test, Atelier.Test.Suite],
        "Observability and introspection": [
          Atelier.Middleware.Observability,
          Atelier.Correlation.Ambient,
          Atelier.API
        ]
      ]
    ]
  end
end

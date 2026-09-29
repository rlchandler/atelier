defmodule Atelier.API do
  @moduledoc """
  The public surface of this library, as data.

  One list, read by three things that would otherwise drift apart: the ExDoc
  config that decides what `mix docs` publishes, the boundary test that fails
  the build when a host names something else, and this moduledoc. An API
  documented as one thing and enforced as another is worse than an undocumented
  one, because it is believed.

  Adding a name here is a deliberate edit with a reviewer attached. That is the
  point — when a host needs something not on this list, the right answer is
  almost always a new function on `Atelier`, and making the alternative
  slightly annoying is what keeps that true.

  ## What is on it, and why each one has to be

  `Atelier` and `Atelier.Test` are the two facades.

  Six behaviours, because `@behaviour` names a module and hiding it behind an
  alias would hide the compiler's "function required by behaviour X is not
  implemented" message — one of the most useful things a host gets:
  `Atelier.Runtime`, `Atelier.Tools.Registry`,
  `Atelier.Middleware.Registry`, `Atelier.Context.Registry`,
  `Atelier.Engine.Host` — what a host adds around a composition run,
  `Atelier.Engine.Driver` — the loop between its nodes,
  `Atelier.Patterns.Pattern` — a shape of composition — and
  `Atelier.Correlation.Links`, where a correlation value leads.

  One behaviour a host implements to put the assistant on a screen of its
  own: `Atelier.Assistant.Surface` — what the assistant reads there and what
  it may do.

  Two modules a host calls from where it sees things happen:
  `Atelier.Correlation.Ambient`, for correlation the process carries, and
  `Atelier.Traces.Capture`, for a host that captures traces on a framework
  the library has no middleware for. And `Atelier.Runtime.Sagents.Observability`,
  the shipped capture middleware a host's registry names.

  Three structs, because a pattern match names its module and Elixir has no
  mechanism to change that: `Atelier.Definition`, `Atelier.Actor`, and
  `Atelier.Subject` — what a fixture, a case, or a run is about — and
  `Atelier.Providers`, which reads the provider table a host configures.

  Two macro modules, because a macro has to be imported where it expands:
  `Atelier.Router` and `Atelier.Test.Suite`.

  One runtime adapter a host names in config and may call directly:
  `Atelier.Runtime.Sagents`.

  And `Atelier.Migration`, which a host's
  migration files reference through
  `Atelier.migrate/1` but whose moduledoc is where the version history
  lives.

  Everything else — 90-odd modules — is internal. Internal here means *a host
  should not name it*, not *nobody may read it*: every moduledoc stays, and
  `mix docs.internal` publishes all of them.

  ## Records you receive without naming

  A handful of schemas are internal by that rule and still have to be readable:
  `published_version/1` returns one, a composition driver is handed one, a trace is
  one. A host never writes `Atelier.Schema.Version` in its own code, and it
  holds the struct constantly — so `documented_modules/0` publishes them while
  `public_modules/0`, which is what the boundary test enforces, does not.

  Two different questions, and conflating them made the published docs show
  `Atelier.Schema.Version.t()` as a return type nobody could click.
  """

  @public [
    Atelier,
    Atelier.Test,
    Atelier.Test.Suite,
    Atelier.Runtime,
    Atelier.Runtime.Sagents,
    Atelier.Tool,
    Atelier.Tools.Registry,
    Atelier.Middleware.Registry,
    Atelier.Context.Registry,
    Atelier.Correlation.Links,
    Atelier.Correlation.Ambient,
    Atelier.Files,
    Atelier.Traces.Capture,
    Atelier.Runtime.Sagents.Observability,
    Atelier.Assistant.Surface,
    Atelier.Engine.Host,
    Atelier.Engine.Driver,
    Atelier.Patterns.Pattern,
    Atelier.Definition,
    Atelier.Actor,
    Atelier.Subject,
    Atelier.Providers,
    Atelier.Router,
    Atelier.Migration,
    Atelier.API
  ]

  @doc "Every module a host application may name."
  @spec public_modules() :: [module()]
  def public_modules, do: @public

  # Structs a host is handed by a public function or callback. Readable, and
  # still not nameable: they are Ecto schemas, they change with the schema
  # version, and a host that pattern-matched one would be coupled to a shape
  # this library reserves the right to move.
  @value_types [
    Atelier.Schema.Agent,
    Atelier.Schema.Version,
    Atelier.Schema.Composition,
    Atelier.Schema.CompositionVersion,
    Atelier.Schema.Run,
    Atelier.Schema.ChangeRequest,
    Atelier.Schema.Trace,
    Atelier.Schema.TraceEvent,
    Atelier.Definition.ContextVariable
  ]

  # Tasks a host runs from a shell. Not nameable either — nothing should call a
  # Mix task from application code — and a reader who meets `mix atelier.test`
  # in the README should be able to click it and find out what it does.
  @tasks [
    Mix.Tasks.Atelier.Test,
    Mix.Tasks.Atelier.Snapshot,
    Mix.Tasks.Atelier.Import,
    Mix.Tasks.Atelier.Push,
    Mix.Tasks.Atelier.Pull
  ]

  @doc """
  Everything the published documentation shows.

  The public API, plus the records it hands back and the Mix tasks a host runs.
  Wider than `public_modules/0` on purpose — see the moduledoc.
  """
  @spec documented_modules() :: [module()]
  def documented_modules, do: @public ++ @value_types ++ @tasks

  @doc "Whether the published documentation shows this module."
  @spec documented?(module()) :: boolean()
  def documented?(module) when is_atom(module), do: module in documented_modules()

  @doc "Whether a host may name this module."
  @spec public?(module()) :: boolean()
  def public?(module) when is_atom(module), do: module in @public

  @doc """
  The public modules as strings, for a test that reads source text.

  A boundary test greps rather than compiles — it has to catch a reference in a
  file that would not compile, which is exactly the case it exists for.
  """
  @spec public_names() :: [String.t()]
  def public_names, do: Enum.map(@public, &inspect/1)

  @doc """
  Modules only a test suite may name.

  `lib/` naming one of these is the failure the boundary test exists to catch: a
  helper that can force a publish has no business in application code.
  """
  @spec test_only_modules() :: [module()]
  def test_only_modules, do: [Atelier.Test, Atelier.Test.Suite]
end

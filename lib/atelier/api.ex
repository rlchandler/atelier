defmodule Atelier.API do
  @facades [
    Atelier,
    Atelier.Runner,
    Atelier.Test,
    Atelier.Test.Suite,
    Atelier.Test.RuntimeConformance,
    Atelier.Test.StoreConformance
  ]

  # A macro has to be imported where it expands, so the module a host writes
  # `use` against is public by construction.
  @macros [
    Atelier.Router,
    Atelier.Test.Suite,
    Atelier.Test.RuntimeConformance,
    Atelier.Test.StoreConformance
  ]

  # Structs a host holds, matches on, or builds. Public because a pattern match
  # names its module.
  @values [
    Atelier.Definition,
    Atelier.Actor,
    Atelier.Subject,
    Atelier.Providers,
    Atelier.Stream.Event
  ]

  # Named in config, called directly, or referenced from a migration file.
  @named [
    Atelier.Ports,
    Atelier.Traces.Capture,
    Atelier.Runtime.Sagents,
    Atelier.Runtime.Sagents.Observability,
    Atelier.Runtime.LangChain,
    Atelier.Correlation.Ambient,
    Atelier.Migration,
    Atelier.Store.Ecto,
    Atelier.Store.HTTP,
    Atelier.Stream,
    Atelier.Blobs.Database,
    Atelier.API
  ]

  @public Enum.uniq(@facades ++ @macros ++ Atelier.Ports.modules() ++ @values ++ @named)

  @moduledoc """
  The public surface of this library, as data.

  One list, read by three things that would otherwise drift apart: the ExDoc
  config that decides what `mix docs` publishes, the boundary test that fails
  the build when a host names something else, and the summary below — which is
  generated from the list rather than written beside it, because the version
  that was written beside it had drifted to saying "six behaviours" above a list
  of eight.

  Adding a name here is a deliberate edit with a reviewer attached. That is the
  point — when a host needs something not on this list, the right answer is
  almost always a new function on `Atelier`, and making the alternative
  slightly annoying is what keeps that true.

  ## What is on it

  #{Atelier.API.Summary.counts(@facades, @macros, @values, @named, @public)}

  ### The facades

  `Atelier` is what a host calls. `Atelier.Test` and `Atelier.Test.Suite` are
  what its suite calls, and the boundary test fails a build where application
  code names either: they can force a publish, fabricate a run, and swap the
  configured runtime.

  ### The ports

  Every behaviour a host or an adapter implements, declared in
  `Atelier.Ports` — which is checked against the compiler rather than described,
  so a behaviour cannot be added without appearing there.

  #{Atelier.API.Summary.ports()}

  A `@behaviour` names a module, and hiding one behind an alias would hide the
  compiler's "function required by behaviour X is not implemented" message,
  which is one of the most useful things a host gets.

  ### The values

  #{Atelier.API.Summary.values(@values)}

  A pattern match names its module and Elixir has no mechanism to change that,
  so a struct a host matches on is public whether anybody planned it or not.

  ### The rest

  #{Atelier.API.Summary.rest(@macros, @named)}

  Everything else is internal. Internal here means *a host should not name it*,
  not *nobody may read it*: every moduledoc stays, and `mix docs.internal`
  publishes all of them.

  ## Records you receive without naming

  A handful of schemas are internal by that rule and still have to be readable:
  `published_version/1` returns one, a composition driver is handed one, a trace
  is one. A host never writes `Atelier.Schema.Version` in its own code, and it
  holds the struct constantly — so `documented_modules/0` publishes them while
  `public_modules/0`, which is what the boundary test enforces, does not.

  Two different questions, and conflating them made the published docs show
  `Atelier.Schema.Version.t()` as a return type nobody could click.
  """

  @doc "Every module a host application may name."
  @spec public_modules() :: [module()]
  def public_modules, do: @public

  @doc "The facades: what a host calls, and what its suite calls."
  @spec facades() :: [module()]
  def facades, do: @facades

  @doc "Modules whose macros a host writes `use` against."
  @spec macro_modules() :: [module()]
  def macro_modules, do: @macros

  @doc "Structs a host holds, matches on, or builds."
  @spec value_modules() :: [module()]
  def value_modules, do: @values

  @doc "Modules a host names in config, calls directly, or references from a migration."
  @spec named_modules() :: [module()]
  def named_modules, do: @named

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
  def test_only_modules,
    do: [Atelier.Test, Atelier.Test.Suite, Atelier.Test.RuntimeConformance]
end

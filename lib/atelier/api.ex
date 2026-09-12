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
  `Atelier.LLM`, `Atelier.Runtime`, `Atelier.Tools.Registry`,
  `Atelier.Middleware.Registry`, `Atelier.Context.Registry`,
  `Atelier.Chains.Host` — what a host adds around a chain run,
  `Atelier.Chains.Driver` — the loop between its steps — and
  `Atelier.Correlation.Links`, where a correlation value leads.

  One behaviour a host implements to put the assistant on a screen of its
  own: `Atelier.Assistant.Surface` — what the assistant reads there and what
  it may do.

  Two modules a host calls from where it sees things happen:
  `Atelier.Correlation.Ambient`, for correlation the process carries, and
  `Atelier.Traces.Capture`, for a host that captures traces on a framework
  the library has no middleware for. And `Atelier.Middleware.Observability`,
  the shipped capture middleware a host's registry names.

  Three structs, because a pattern match names its module and Elixir has no
  mechanism to change that: `Atelier.Definition`, `Atelier.Actor`, and
  `Atelier.Subject` — what a fixture, a case, or a run is about — and
  `Atelier.Chain`, a chain being described before anything writes it down.

  Two macro modules, because a macro has to be imported where it expands:
  `Atelier.Router` and `Atelier.Test.Suite`.

  One runtime adapter a host names in config and may call directly:
  `Atelier.Runtime.Sagents`.

  And `Atelier.Migration`, which a host's migration files reference through
  `Atelier.migrate/1` but whose moduledoc is where the version history
  lives.

  Everything else — 90-odd modules — is internal. Internal here means *a host
  should not name it*, not *nobody may read it*: every moduledoc stays, and
  `mix docs.internal` publishes all of them.
  """

  @public [
    Atelier,
    Atelier.Test,
    Atelier.Test.Suite,
    Atelier.LLM,
    Atelier.Runtime,
    Atelier.Runtime.Sagents,
    Atelier.Tools.Registry,
    Atelier.Middleware.Registry,
    Atelier.Context.Registry,
    Atelier.Chains.Host,
    Atelier.Chains.Driver,
    Atelier.Correlation.Links,
    Atelier.Correlation.Ambient,
    Atelier.Files,
    Atelier.Traces.Capture,
    Atelier.Middleware.Observability,
    Atelier.Assistant.Surface,
    Atelier.Definition,
    Atelier.Actor,
    Atelier.Subject,
    Atelier.Chain,
    Atelier.Router,
    Atelier.Migration,
    Atelier.API
  ]

  @doc "Every module a host application may name."
  @spec public_modules() :: [module()]
  def public_modules, do: @public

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

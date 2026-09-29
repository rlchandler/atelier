defmodule Atelier.Test.FrameworkStub do
  @moduledoc """
  The framework this package's suite pretends its host has.

  The control plane depends on no agent framework, so its own suite cannot use
  one — and most of what the suite exercises does not need one: versioning,
  review, the publish gate, runs recorded through a stub. The one thing that
  does is the *middleware catalog*, because the publish gate refuses a
  definition naming middleware nothing implements, and what exists is a
  framework's own list.

  So this reports the names the seeded definitions use, mapped to stand-in
  modules that hold config and do nothing. A test that wants the real mapping
  wants `atelier_sagents`, whose suite configures the real adapter.

  `run/3` raises rather than answering: a test that reaches a provider through
  this has forgotten `Atelier.Test.install_stub_runtime/1`, and a canned reply
  here would hide that.
  """

  @behaviour Atelier.Runtime

  defmodule Middleware do
    @moduledoc "A stand-in for one of the framework's middleware. Holds config, does nothing."
    def init(opts), do: {:ok, Map.new(opts)}
    def after_model(state, _config), do: {:ok, state}
  end

  @impl Atelier.Runtime
  def capabilities, do: %{modes: Atelier.Runtime.modes(), interrupts: false}

  @impl Atelier.Runtime
  def middleware_catalog do
    [
      {"ConversationTitle", Middleware, "Names a conversation from its first turns.", false, []},
      {"Summarization", Middleware, "Summarises older turns to stay in budget.", true, []},
      {"Observability", Middleware, "Records what the agent did as a trace.", false, []}
    ]
  end

  @impl Atelier.Runtime
  # Where capture would hook in, if this stand-in had a turn loop to hook into.
  # It exists so the control plane's suite can prove that `Atelier.Observability`
  # asks the adapter for the entry and hands it the process's correlation —
  # which module comes back is the adapter's own test.
  def capture_middleware(opts), do: {Middleware, opts}

  @impl Atelier.Runtime
  def run(_definition, _input, _opts) do
    raise "Atelier.Test.FrameworkStub cannot run anything — install the stub runtime " <>
            "(Atelier.Test.install_stub_runtime/1) or move the test to atelier_sagents"
  end
end

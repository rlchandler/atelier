defmodule Atelier.Test.Middleware.OnboardingStructured do
  @moduledoc """
  A stand-in for a host's `OnboardingStructured` middleware: takes the options
  the contract declares and touches nothing. What the suite checks is that a
  definition naming it resolves, builds, and carries its config.

  It declares no behaviour on purpose. The behaviour belongs to the agent
  framework, which is `atelier_sagents`' dependency and not this package's —
  and nothing here needs it, because what this stands in for is a *name in a
  contract*, not a working middleware.
  """

  def init(opts) do
    {:ok,
     %{
       conversation_id: Keyword.get(opts, :conversation_id),
       field: Keyword.get(opts, :field)
     }}
  end

  def after_model(state, _config), do: {:ok, state}
end

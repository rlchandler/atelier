defmodule Atelier.TestMiddleware.OnboardingStructured do
  @moduledoc """
  A stand-in for a host's `OnboardingStructured` middleware: takes the options
  the contract declares and touches nothing. What the suite checks is that a
  definition naming it resolves, builds, and carries its config.
  """

  @behaviour Sagents.Middleware

  @impl true
  def init(opts) do
    {:ok,
     %{
       conversation_id: Keyword.get(opts, :conversation_id),
       field: Keyword.get(opts, :field)
     }}
  end

  @impl true
  def after_model(state, _config), do: {:ok, state}
end

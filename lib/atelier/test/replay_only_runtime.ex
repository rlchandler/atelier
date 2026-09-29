defmodule Atelier.Test.ReplayOnlyRuntime do
  @moduledoc """
  A runtime that serves replay and nothing else.

  Exists so a test can prove the builder refuses a mode rather than attempting
  one — the case a host on a framework the library has no adapter for would hit.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Runtime

  @impl Atelier.Runtime
  def capabilities, do: %{modes: [:replay], interrupts: false}

  @impl Atelier.Runtime
  def run(_definition, _input, _opts \\ []), do: {:error, :not_implemented}
end

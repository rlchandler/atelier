defmodule Atelier.Tests.ExUnit do
  @moduledoc """
  Deprecated. Use `Atelier.Test.Suite`.

  The generated-suite macro moved into the `Atelier.Test` namespace, where
  the rest of the testing API lives. This shim keeps `use
  Atelier.Tests.ExUnit` working for one release; it will be removed after
  that.

  Internal. The public API is `Atelier`.
  """
  @moduledoc deprecated: "Use Atelier.Test.Suite instead"

  @doc false
  defmacro __using__(opts) do
    IO.warn(
      "use Atelier.Tests.ExUnit is deprecated; use Atelier.Test.Suite instead",
      Macro.Env.stacktrace(__CALLER__)
    )

    quote do
      use Atelier.Test.Suite, unquote(opts)
    end
  end
end

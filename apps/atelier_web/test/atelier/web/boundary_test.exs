defmodule Atelier.Web.BoundaryTest do
  @moduledoc """
  The builder against its own boundary.

  It depends on `atelier` and on Phoenix, and on no adapter: which framework
  runs a node is configuration, and a screen that named one would be a screen
  that only works for hosts running that one.
  """

  use Atelier.Test.Boundary,
    forbidden: [
      {~r/(?:alias|import|use)\s+Atelier\.Runtime\.(?:Sagents|LangChain)\b/,
       "an adapter — the screens run whatever the host configured"},
      {~r/(?:alias|import|use)\s+(?:LangChain|Sagents)\b/, "a framework"}
    ]
end

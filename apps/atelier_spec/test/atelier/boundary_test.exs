defmodule Atelier.Spec.BoundaryTest do
  @moduledoc """
  The specification against its own boundary.

  One dependency, and it is the wire format's. No Ecto, no Phoenix, no agent
  framework: an adapter has to be able to read what a definition *is* without
  taking a database with it, and that is only true while this stays true.

  It does not use `Atelier.Test.Boundary`: the kit ships from `atelier`, which
  depends on this package. A check that reached for it would be the cycle the
  split exists to avoid — so this one is written out, and it is short.
  """

  use ExUnit.Case, async: true

  @sources Path.wildcard("lib/**/*.ex")

  @forbidden [
    {~r/(?:alias|import|use)\s+Ecto\b/, "Ecto — the specification is values, not rows"},
    {~r/%Ecto\./, "Ecto — the specification is values, not rows"},
    {~r/(?:alias|import|use)\s+Phoenix\b/, "Phoenix — the specification has no screens"},
    {~r/(?:alias|import|use)\s+(?:LangChain|Sagents)\b/,
     "a framework — the specification names none"},
    {~r/(?:alias|import|use)\s+Atelier\.(?:Web|Runtime)\b/, "a package that depends on this one"}
  ]

  test "the check is looking at real files" do
    assert @sources != [], "no source files found — did the glob go stale?"
  end

  test "it references only what it depends on" do
    offenders =
      for path <- @sources,
          source = File.read!(path),
          {pattern, what} <- @forbidden,
          source =~ pattern,
          do: "#{path} names #{what}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  test "it never names a host application" do
    names = Enum.map([{"Ai", "Teammate"}, {"ai_", "teammate"}], fn {a, b} -> a <> b end)

    offenders =
      Enum.filter(@sources, fn path ->
        source = File.read!(path)
        Enum.any?(names, &String.contains?(source, &1))
      end)

    assert offenders == [], Enum.join(offenders, "\n")
  end
end

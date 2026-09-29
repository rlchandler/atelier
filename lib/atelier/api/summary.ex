defmodule Atelier.API.Summary do
  @moduledoc """
  The sentences `Atelier.API`'s moduledoc is built from.

  A count written by hand beside a list is a count that will be wrong, and the
  one in this library was: "six behaviours" above a list of eight, for long
  enough that nobody noticed. Each label carries its own plural, because an
  automatic `<> "s"` turns "name in config or a migration" into something no
  reader should have to forgive. These functions are interpolated into that
  moduledoc at compile time, so the prose cannot disagree with the list it
  describes.

  A separate module because a moduledoc is evaluated while its own module is
  still being defined, so `Atelier.API` cannot call itself to describe itself.
  It hands its lists over instead.

  Internal. The public API is `Atelier`.
  """

  @doc "One line per category, with the count each list actually has."
  @spec counts([module()], [module()], [module()], [module()], [module()]) :: String.t()
  def counts(facades, macros, values, named, public) do
    lines =
      [
        {"facade", "facades", length(facades)},
        {"port", "ports", length(Atelier.Ports.modules())},
        {"value", "values", length(values)},
        {"macro module", "macro modules", length(macros)},
        {"name in config or a migration", "names in config or a migration", length(named)}
      ]
      |> Enum.map_join("\n", fn {one, many, count} ->
        "  * #{count} #{if count == 1, do: one, else: many}"
      end)

    lines <>
      "\n\nA module may be more than one of those, so the total is " <>
      "#{length(public)} names, not their sum."
  end

  @doc "Every port, who implements it, and whether anything runs without it."
  @spec ports() :: String.t()
  def ports do
    Enum.map_join(Atelier.Ports.all(), "\n", fn port ->
      "  * `#{inspect(port.module)}` — #{port.summary} " <>
        "*#{port.implementor}#{if port.required, do: ", required"}.*"
    end)
  end

  @doc "The structs a host holds."
  @spec values([module()]) :: String.t()
  def values(modules), do: list(modules)

  @doc "The macro modules and the names a host writes in config."
  @spec rest([module()], [module()]) :: String.t()
  def rest(macros, named) do
    "Macros, which have to be imported where they expand: #{list(macros)}.\n\n" <>
      "Named in config, called directly, or referenced from a migration: #{list(named)}."
  end

  defp list(modules), do: Enum.map_join(modules, ", ", &"`#{inspect(&1)}`")
end

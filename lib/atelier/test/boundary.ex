defmodule Atelier.Test.Boundary do
  @moduledoc """
  The checks every package in this library runs against its own source.

  Five repositories now, and the compiler enforces most of what used to need a
  test: `atelier` naming a module from `atelier_web` does not build, because the
  dependency runs the other way and the module is not there. What the compiler
  still cannot see is a name in a moduledoc, a comment or a string — and those
  matter, because a reference to an adapter in the control plane's prose is how
  the coupling grows back before the code does.

      defmodule MyPackage.BoundaryTest do
        use Atelier.Test.Boundary,
          forbidden: [{~r/alias\\s+Atelier\\.Web\\./, "the builder's screens"}]
      end

  It ships for the same reason the rest of the kit does: the packages are
  separate, and a rule that lived in one of them would only ever check that one.

  Test support. A host has no reason to use it.
  """

  @doc """
  Whether a source path is the testing kit itself.

  The one exemption from "application code never calls the testing API", and a
  named function rather than an inline filter because it was wrong for a while
  and nothing could say so. It matched `"/atelier/test"` anywhere in the path,
  which also exempted `lib/atelier/tests/` — the regression-library context,
  ordinary application code — so the check had a hole shaped exactly like the
  thing it exists to catch, and a deprecated shim was sitting in it. Being a
  function, it can be asserted on directly, which `Atelier.BoundaryTest` does.
  """
  @spec kit?(Path.t()) :: boolean()
  def kit?(path), do: path =~ ~r{/atelier/test(\.ex$|/)}

  @doc false
  defmacro __using__(opts) do
    forbidden = Keyword.get(opts, :forbidden, [])
    root = Keyword.get(opts, :root, "lib/**/*.ex")

    quote do
      use ExUnit.Case, async: true

      @sources Path.wildcard(unquote(root))
      @forbidden unquote(forbidden)

      # Consumers this library was extracted from or written against. A host
      # name appearing in library source is a bug even when it compiles.
      #
      # Held as fragments so this file does not match its own rule. Spelling
      # them out here and then excluding this path would work until somebody
      # moved the file, and would read as an exemption rather than as the
      # mechanical thing it is.
      @host_names Enum.map([{"Ai", "Teammate"}, {"ai_", "teammate"}], fn {a, b} -> a <> b end)

      describe "this package's boundary" do
        test "the check is looking at real files" do
          # One that silently matches nothing passes forever.
          assert @sources != [], "no source files found — did the glob go stale?"
        end

        test "it never names a host application" do
          offenders =
            Enum.filter(@sources, fn path ->
              source = File.read!(path)
              Enum.any?(@host_names, &String.contains?(source, &1))
            end)

          assert offenders == [],
                 """
                 Host names found in library source:

                 #{Enum.map_join(offenders, "\n", &("  " <> &1))}

                 Take what you need through Atelier.Config or a port, and write
                 the docs for whoever installs this next — not for us.
                 """
        end

        test "application code never calls the testing API" do
          # The kit can force a publish, fabricate a run, and swap the
          # configured runtime. It ships, because a host's suite needs it — so
          # what keeps it out of deployed code is this, not its absence.
          #
          # Calling or aliasing it, not mentioning it: the facade's moduledoc
          # names `Atelier.Test` on purpose, and a check that cannot tell prose
          # from a call would force it to stop.
          used =
            ~r/(?:alias|import|require|use)\s+Atelier\.Test\b|Atelier\.Test(?:\.\w+)*\.[a-z_]\w*[!?]?\(/

          offenders =
            @sources
            |> Enum.reject(&Atelier.Test.Boundary.kit?/1)
            |> Enum.filter(&(File.read!(&1) =~ used))

          assert offenders == [],
                 """
                 The testing API is named from application code:

                 #{Enum.map_join(offenders, "\n", &("  " <> &1))}

                 It belongs in a suite, not in code somebody deploys.
                 """
        end

        test "it references only what it depends on" do
          offenders =
            for path <- @sources,
                source = File.read!(path),
                {pattern, what} <- @forbidden,
                source =~ pattern,
                do: "#{path} names #{what}"

          assert offenders == [],
                 """
                 This package named something it does not depend on:

                 #{Enum.map_join(offenders, "\n", &("  " <> &1))}

                 The compiler catches the call. This catches the mention, which
                 is what grows back into a call.
                 """
        end

        test "every public module this package owns exists" do
          # `Atelier.API`'s allow-list spans every package, so only the ones
          # this repository ships can be checked here — and each one is checked
          # in the repository that ships it.
          missing =
            Atelier.API.public_modules()
            |> Enum.filter(&owned?/1)
            |> Enum.reject(&Code.ensure_loaded?/1)

          assert missing == [],
                 "Atelier.API names modules this package should ship and does not: " <>
                   inspect(missing)
        end
      end

      # A module is this package's when a source file here defines it.
      defp owned?(module) do
        defined = "defmodule #{inspect(module)} do"

        Enum.any?(@sources, &String.contains?(File.read!(&1), defined))
      end
    end
  end
end

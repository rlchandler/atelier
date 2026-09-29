defmodule Atelier.BoundaryTest do
  @moduledoc """
  The library boundary, checked in the one place the compiler cannot.

  This package is a separate application, so a direct reference to a host module
  fails to compile — that is the real enforcement. What the compiler does not
  catch is a host name in a moduledoc, a comment, or a string, and those matter
  too: documentation that names one particular consumer reads wrongly for every
  other one, and it is how an assumption sneaks back in ahead of the code.
  """

  use ExUnit.Case, async: true

  # Consumers this library was extracted from or written against. A host name
  # appearing in library source is a bug even when it compiles.
  @host_names ~w(AiTeammate ai_teammate)

  test "library source never names a host application" do
    offenders =
      "lib/**/*.ex"
      |> Path.wildcard()
      |> Enum.filter(fn path ->
        source = File.read!(path)
        Enum.any?(@host_names, &String.contains?(source, &1))
      end)

    assert offenders == [],
           """
           Host names found in library source:

           #{Enum.map_join(offenders, "\n", &("  " <> &1))}

           Take what you need through Atelier.Config or a behaviour, and
           write the docs for whoever installs this next — not for us.
           """
  end

  test "application code never names the testing API" do
    # A separate `only: :test` package would make Atelier.Test *absent* from
    # a production build. That is not achievable inside one package — Mix
    # compiles a dependency under its own MIX_ENV, which defaults to :prod
    # whatever the parent is doing — so this test carries the guarantee instead,
    # and carries it better: absence produces an unknown-module error at the
    # point somebody was already determined to call it; this fails the build with
    # a file and a line.
    # Calling it or aliasing it, not mentioning it: the facade's moduledoc and
    # the allow-list both name `Atelier.Test` on purpose, and a test that
    # cannot tell prose from a call would force them to stop.
    used =
      ~r/(?:alias|import|require|use)\s+Atelier\.Test\b|Atelier\.Test(?:\.\w+)*\.[a-z_]\w*[!?]?\(/

    offenders =
      "lib/**/*.ex"
      |> Path.wildcard()
      |> Enum.reject(&String.starts_with?(&1, "lib/atelier/test"))
      |> Enum.filter(&(File.read!(&1) =~ used))

    assert offenders == [],
           """
           Atelier.Test named from library application code:

           #{Enum.map_join(offenders, "\n", &("  " <> &1))}

           It can force a publish, fabricate a run, and swap the configured
           runtime. Those belong in a suite, not in code somebody deploys.
           """
  end

  test "every public module in the allow-list exists" do
    # The allow-list drives both the docs filter and the host's boundary test.
    # A typo in it would quietly widen one and narrow the other.
    missing = Enum.reject(Atelier.API.public_modules(), &Code.ensure_loaded?/1)

    assert missing == [], "Atelier.API names modules that do not exist: #{inspect(missing)}"
  end

  test "the check is looking at real files" do
    # A boundary test that silently matches nothing passes forever.
    assert Path.wildcard("lib/**/*.ex") != [], "no library files found — did the glob go stale?"
  end
end

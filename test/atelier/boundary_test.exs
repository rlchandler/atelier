defmodule Atelier.BoundaryTest do
  @moduledoc """
  The control plane against its own boundary.

  It depends on `atelier_spec` and nothing else of ours, so naming the builder
  or an adapter is a reference to a package that is not there. The compiler says
  so for a call; this says so for a mention.
  """

  use Atelier.Test.Boundary,
    forbidden: [
      {~r/(?:alias|import|use)\s+Atelier\.Web\.(?!Assistant\b)/, "the builder's screens"},
      {~r/(?:alias|import|use)\s+Atelier\.Runtime\.(?:Sagents|LangChain)\b/,
       "an adapter — ask the runtime through Atelier.Runtime.optional/3"},
      {~r/Atelier\.Runtime\.(?:Sagents|LangChain)(?:\.\w+)*\.[a-z_]\w*\(/,
       "an adapter — ask the runtime through Atelier.Runtime.optional/3"},
      {~r/(?:alias|import|use)\s+(?:LangChain|Sagents|Phoenix\.Component)\b/,
       "a framework — the control plane reads none"}
    ]

  describe "the one soft reference" do
    test "the builder's surfaces are reached through apply/3, or not at all" do
      # `Atelier.assistant_surfaces/0` asks the builder for its own inventory.
      # Through `apply/3`, because this package compiles without it — and that
      # is the single exception the rules above carve out.
      source = File.read!("lib/atelier.ex")

      assert source =~ "apply(Atelier.Web.Assistant, :surfaces, [])"
      refute source =~ "Atelier.Web.Assistant.surfaces("
    end
  end

  describe "the one exemption" do
    # `Atelier.Test.Boundary.kit?/1` decides what the "application code never
    # calls the testing API" check skips. It used to skip more than the kit, and
    # `Atelier.Tests.ExUnit` — a deprecated shim for `Atelier.Test.Suite` — sat
    # in the gap through every run of the check meant to catch it.
    test "it covers the kit" do
      assert Atelier.Test.Boundary.kit?("lib/atelier/test.ex")
      assert Atelier.Test.Boundary.kit?("lib/atelier/test/seed.ex")
      assert Atelier.Test.Boundary.kit?("lib/atelier/test/tools/code_scan.ex")
    end

    test "it does not cover the regression-library context" do
      refute Atelier.Test.Boundary.kit?("lib/atelier/tests.ex")
      refute Atelier.Test.Boundary.kit?("lib/atelier/tests/runner.ex")
      refute Atelier.Test.Boundary.kit?("lib/atelier/tests/cassette.ex")
    end
  end

  describe "the ports" do
    test "every one is a module that really declares callbacks" do
      # The inventory in `Atelier.Ports` is prose until something checks it
      # against the compiler. A port that stopped being a behaviour fails here.
      offenders =
        for port <- Atelier.Ports.all(),
            not behaviour?(port.module),
            do: "#{inspect(port.module)} declares no callbacks"

      assert offenders == [], Enum.join(offenders, "\n")
    end

    test "every public behaviour this package can see is a declared port" do
      # The direction that rots: a behaviour added to the public API and not to
      # the inventory would be a contract nobody could find.
      offenders =
        for module <- Atelier.API.public_modules(),
            behaviour?(module),
            not Atelier.Ports.port?(module),
            do: "#{inspect(module)} is a public behaviour and not in Atelier.Ports"

      assert offenders == [], Enum.join(offenders, "\n")
    end
  end

  describe "the doc groups" do
    # The umbrella had one doc set for four packages, and `config/doc_groups.exs`
    # to keep it agreeing with `Atelier.API`. Five repositories cannot build one
    # doc set, so each publishes its own — and this is the half of that check
    # which still applies: the groups here, against the API list here.
    #
    # Scoped to modules this application ships. `Atelier.API` publishes names
    # from every package in the set — the router, the two adapters, the values —
    # and this repository has no business grouping those. Each of them is
    # grouped where it is built, and checked by the same test there.
    test "every module they name is one this package publishes" do
      # `documented?/1` rather than `public?/1`: the doc set is wider than the
      # names a host may write, by exactly the schemas it hands back and the
      # Mix tasks it runs — and `mix docs` filters on the same predicate.
      offenders =
        for {group, modules} <- Mix.Project.get!().groups_for_modules(),
            module <- modules,
            not Atelier.API.documented?(module),
            do: "#{inspect(module)} is in #{group} and is not documented"

      assert offenders == [], Enum.join(offenders, "\n")
    end

    test "every documented module this package ships is in one of them" do
      grouped =
        Mix.Project.get!().groups_for_modules()
        |> Enum.flat_map(fn {_group, modules} -> modules end)
        |> MapSet.new()

      offenders =
        for module <- Atelier.API.documented_modules(),
            ours?(module),
            module not in grouped,
            do: "#{inspect(module)} is documented and in no doc group"

      assert offenders == [], Enum.join(offenders, "\n")
    end
  end

  # Modules this application ships, as opposed to ones a dependency or a sibling
  # repository does. Asked of the loaded module rather than of a path, because a
  # dependency arrives as a beam file and has no source here to look at.
  defp ours?(module) do
    Code.ensure_loaded?(module) and :application.get_application(module) == {:ok, :atelier}
  end

  defp behaviour?(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :behaviour_info, 1) and
      module.behaviour_info(:callbacks) != []
  end
end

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

  defp behaviour?(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :behaviour_info, 1) and
      module.behaviour_info(:callbacks) != []
  end
end

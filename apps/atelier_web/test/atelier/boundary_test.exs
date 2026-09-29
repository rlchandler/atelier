defmodule Atelier.BoundaryTest do
  @moduledoc """
  The boundaries between the packages, and between the library and its hosts —
  checked in the places the compiler cannot.

  Since the split, most of this *is* compiled: `atelier` naming a module from
  `atelier_web` fails to build, because the dependency runs the other way. That
  is the real enforcement and it is why the split was worth doing. What the
  compiler still cannot see is a name in a moduledoc, a comment or a string, and
  those matter too — a reference to an adapter in the control plane's prose is
  how the coupling grows back before the code does.

  It lives in `atelier_web` because this is the only package whose dependencies
  are the whole product: a check run where half the packages are absent passes
  by not looking.
  """

  use ExUnit.Case, async: true

  @apps Path.wildcard(Path.expand("../../../*", __DIR__)) |> Enum.filter(&File.dir?/1)

  # Consumers this library was extracted from or written against. A host name
  # appearing in library source is a bug even when it compiles.
  @host_names ~w(AiTeammate ai_teammate)

  defp sources(app), do: Path.wildcard(Path.join([app, "lib", "**", "*.ex"]))

  defp app_name(path), do: Path.basename(path)

  describe "the library against its hosts" do
    test "no package's source names a host application" do
      offenders =
        for app <- @apps,
            path <- sources(app),
            source = File.read!(path),
            Enum.any?(@host_names, &String.contains?(source, &1)),
            do: path

      assert offenders == [],
             """
             Host names found in library source:

             #{lines(offenders)}

             Take what you need through Atelier.Config or a port, and write the
             docs for whoever installs this next — not for us.
             """
    end

    test "application code never names the testing API" do
      # `Atelier.Test` can force a publish, fabricate a run, and swap the
      # configured runtime. It ships, because a host's suite needs it — so what
      # keeps it out of deployed code is this, not its absence.
      #
      # Calling it or aliasing it, not mentioning it: the facade's moduledoc and
      # the allow-list both name it on purpose, and a test that cannot tell prose
      # from a call would force them to stop.
      used =
        ~r/(?:alias|import|require|use)\s+Atelier\.Test\b|Atelier\.Test(?:\.\w+)*\.[a-z_]\w*[!?]?\(/

      offenders =
        for app <- @apps,
            path <- sources(app),
            not String.contains?(path, "/lib/atelier/test"),
            File.read!(path) =~ used,
            do: path

      assert offenders == [],
             """
             Atelier.Test named from library application code:

             #{lines(offenders)}

             It belongs in a suite, not in code somebody deploys.
             """
    end
  end

  describe "the packages against each other" do
    # What each package may not *reference*, and why. Prose may name any of
    # these — "the shipped adapter is `Atelier.Runtime.Sagents`" is the most
    # useful sentence in the runtime's docs, and a check that forbade it would
    # make the documentation worse to keep a rule tidy. What is forbidden is an
    # alias, a `use`, or a call: the things that make one package need another.
    defp referenced(module) do
      name = inspect(module) |> String.replace(".", "\\.")

      ~r/(?:alias|import|require|use)\s+#{name}\b|#{name}(?:\.\w+)*\.[a-z_]\w*[!?]?\(|%#{name}\{/
    end

    defp forbidden do
      %{
        "atelier_spec" => [
          {referenced(Ecto.Changeset), "Ecto — the specification is values, not rows"},
          {referenced(Ecto.Query), "Ecto — the specification is values, not rows"},
          {referenced(Phoenix.Component), "Phoenix — the specification has no screens"},
          {referenced(Sagents.Agent), "Sagents — the specification names no framework"},
          {referenced(LangChain.Message), "LangChain — the specification names no framework"},
          {~r/alias\s+Atelier\.Web\b/, "the builder"},
          {referenced(Atelier.Runtime.Sagents), "the shipped adapter"}
        ],
        "atelier" => [
          {~r/(?:alias|import|use)\s+Atelier\.Web\.(?!Assistant\b)/, "the builder's screens"},
          {referenced(Atelier.Runtime.Sagents),
           "an adapter — ask the runtime through Atelier.Runtime.optional/3"},
          {referenced(Atelier.Runtime.Sagents.Observability), "an adapter's capture middleware"},
          {referenced(Atelier.Runtime.LangChain),
           "an adapter — ask the runtime through Atelier.Runtime.optional/3"},
          {referenced(LangChain.Message), "LangChain — the control plane reads no framework"},
          {referenced(Phoenix.Component), "Phoenix — the screens are atelier_web"}
        ]
      }
    end

    test "each package names only what it may" do
      offenders =
        for {app, rules} <- forbidden(),
            dir = Enum.find(@apps, &(app_name(&1) == app)),
            dir != nil,
            path <- sources(dir),
            source = File.read!(path),
            {pattern, what} <- rules,
            source =~ pattern,
            do: "#{path} names #{what}"

      assert offenders == [],
             """
             A package named something it does not depend on:

             #{lines(offenders)}

             The compiler catches the call. This catches the mention, which is
             what grows back into a call.
             """
    end

    test "the control plane's one allowed reference to the builder is the soft one" do
      # `Atelier.assistant_surfaces/0` asks the builder for its own inventory,
      # through `apply/3` so this package still compiles without it. That is the
      # single exception the rule above carves out, and it is narrow on purpose:
      # anything else would be a dependency pointing the wrong way.
      source = File.read!(Path.join(control_plane(), "lib/atelier.ex"))

      assert source =~ "apply(Atelier.Web.Assistant, :surfaces, [])"
      refute source =~ "Atelier.Web.Assistant.surfaces("
    end

    test "every port is a module that really declares callbacks" do
      # The inventory in `Atelier.Ports` is prose until something checks it
      # against the compiler. This is that check: a port that stopped being a
      # behaviour, or was never one, fails here.
      offenders =
        for port <- Atelier.Ports.all(),
            not behaviour?(port.module),
            do: "#{inspect(port.module)} declares no callbacks"

      assert offenders == [], lines(offenders)
    end

    test "every public behaviour is a declared port" do
      # The other direction, which is the one that rots: a behaviour added to the
      # public API and not to the inventory would be a contract nobody could find.
      offenders =
        for module <- Atelier.API.public_modules(),
            behaviour?(module),
            not Atelier.Ports.port?(module),
            do: "#{inspect(module)} is a public behaviour and not in Atelier.Ports"

      assert offenders == [], lines(offenders)
    end
  end

  describe "the published documentation" do
    # ExDoc cannot decide a module's group by asking anything — it matches
    # against an atom, a string or a regex — so the grouping is a literal in
    # `config/doc_groups.exs`. These read the same file the docs config reads, so
    # the one list and the one grouping cannot drift: a module added to the API
    # and not to a group would be published into no section, and nobody would
    # notice.
    test "every published module is in exactly one group" do
      grouped = Enum.flat_map(doc_groups(), fn {_name, modules} -> modules end)

      ungrouped = Atelier.API.documented_modules() -- grouped
      duplicated = grouped -- Enum.uniq(grouped)
      stale = grouped -- Atelier.API.documented_modules()

      assert ungrouped == [], "published and in no group: #{inspect(ungrouped)}"
      assert duplicated == [], "in more than one group: #{inspect(duplicated)}"
      assert stale == [], "grouped and not published: #{inspect(stale)}"
    end

    test "every port is in the ports group" do
      # `Atelier.Tool` is the exception, and deliberately: it is the one port
      # every host writes, so it is under "What you write" where somebody
      # installing the library will meet it.
      {_name, ports} =
        Enum.find(doc_groups(), fn {name, _} -> name == "Ports you may implement" end)

      assert Enum.sort(ports) == Enum.sort(Atelier.Ports.modules() -- [Atelier.Tool])
    end
  end

  describe "the checks themselves" do
    test "they are looking at real files" do
      # A boundary test that silently matches nothing passes forever.
      # A count rather than a list, so adding an adapter is one edit here and not
      # a rewrite of the rules above.
      assert length(@apps) == 5,
             "expected five packages, found #{inspect(Enum.map(@apps, &app_name/1))}"

      for app <- @apps do
        assert sources(app) != [], "no source files found in #{app_name(app)}"
      end
    end

    test "every public module in the allow-list exists" do
      # The allow-list drives both the docs filter and the host's boundary test.
      # A typo in it would quietly widen one and narrow the other.
      missing = Enum.reject(Atelier.API.public_modules(), &Code.ensure_loaded?/1)

      assert missing == [], "Atelier.API names modules that do not exist: #{inspect(missing)}"
    end
  end

  defp control_plane, do: Enum.find(@apps, &(app_name(&1) == "atelier"))

  defp umbrella_root, do: Path.expand("../../../..", __DIR__)

  # The same literal the umbrella's `mix.exs` reads. Not through
  # `Mix.Project.in_project/3`: from inside an app the umbrella is already on
  # the project stack, and pushing it again raises.
  defp doc_groups do
    {groups, _bindings} = Code.eval_file("config/doc_groups.exs", umbrella_root())
    groups
  end

  defp behaviour?(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :behaviour_info, 1) and
      module.behaviour_info(:callbacks) != []
  end

  defp lines(items), do: Enum.map_join(items, "\n", &("  " <> &1))
end

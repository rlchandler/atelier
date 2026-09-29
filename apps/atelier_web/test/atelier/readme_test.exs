defmodule Atelier.ReadmeTest do
  @moduledoc """
  The README is followable, checked rather than believed.

  Install instructions rot in a specific way: they keep working for whoever
  wrote them and stop working for everybody else, because the person who renamed
  the config key had no reason to open a markdown file. Every claim here is one
  that has silently broken in this README before — a `replay:` key that no longer
  exists, a migration pinned to version 8, a module that moved.

  It checks what can be checked from text: that the names it tells you to write
  are real, and that the ones it stopped telling you to write are gone.

  It lives in `atelier_web` because the README describes the whole product, and
  this is the only package whose dependencies are the whole product: a module
  check run where half the packages are absent would pass by not looking.
  """

  use ExUnit.Case, async: true

  @readme File.read!(Path.expand("../../../../README.md", __DIR__))
  @external_resource Path.expand("../../../../README.md", __DIR__)

  test "every config key it names is one the library reads" do
    known =
      ~w(repo pubsub runtime tools middleware tool_registry middleware_registry context_registry spend
         correlation endpoint live_socket_js environment_label req_options
         quarantine_flips quarantine_max_age_days cassette_cadence budget_cap
         transfer_key transfer_read_only secret_key
         correlation_links capture sample_rate redact retention_days only_kinds
         only_correlation collector_high_water assistant files providers)

    named =
      ~r/^\s{2}(\w+):/m
      |> Regex.scan(config_blocks())
      |> Enum.map(fn [_, key] -> key end)
      |> Enum.uniq()

    assert named != [], "no config keys found — did the README's code fences move?"

    assert Enum.reject(named, &(&1 in known)) == [],
           "the README documents config keys the library never reads: " <>
             inspect(Enum.reject(named, &(&1 in known)))
  end

  defp config_blocks do
    ~r/config :atelier,.*?(?=\n```)/s
    |> Regex.scan(@readme)
    |> Enum.map_join("\n", &hd/1)
  end

  @docs Path.expand("../../../../docs", __DIR__)

  # Documents that describe a system that does not exist yet. The checks below
  # read every other file in `docs/` as a claim about the code as it stands, and
  # a plan is not that — it names modules on purpose before they are written.
  @planning ~w(packaging-plans.md development-plan.md)

  defp current_docs do
    @docs
    |> Path.join("*.md")
    |> Path.wildcard()
    |> Enum.reject(&(Path.basename(&1) in @planning))
  end

  test "the docs name modules that exist" do
    # Prose rots in the same way install instructions do, and a code example
    # naming a module that has moved is worse than no example: it is read as
    # current.
    for path <- current_docs() do
      missing =
        ~r/`(Atelier(?:\.\w+)*)`/
        |> Regex.scan(File.read!(path))
        |> Enum.map(fn [_, name] -> Module.concat([name]) end)
        |> Enum.uniq()
        |> Enum.reject(&Code.ensure_loaded?/1)

      assert missing == [],
             "#{Path.basename(path)} names modules that do not exist: #{inspect(missing)}"
    end
  end

  test "the docs call functions that exist" do
    # The module check above misses the thing most likely to be wrong: an
    # example calling a helper that was never written, or one that has since
    # been renamed. Arity is not checked, because defaults make it ambiguous
    # from prose and the name is what rots.
    #
    # `String.to_atom/1` over files in this repository, which is not user input.
    for path <- current_docs() do
      missing =
        ~r/\b(Atelier(?:\.[A-Z]\w*)*)\.([a-z_][\w?!]*)\(/
        |> Regex.scan(File.read!(path))
        |> Enum.map(fn [_, module, fun] ->
          {Module.concat([module]), String.to_atom(fun)}
        end)
        |> Enum.uniq()
        |> Enum.reject(fn {module, fun} ->
          Code.ensure_loaded?(module) and
            Enum.any?(module.__info__(:functions), fn {name, _arity} -> name == fun end)
        end)

      assert missing == [],
             "#{Path.basename(path)} calls functions that do not exist: " <>
               Enum.map_join(missing, ", ", fn {m, f} -> "#{inspect(m)}.#{f}" end)
    end
  end

  test "every module it tells you to write is one that exists" do
    named =
      ~r/`(Atelier(?:\.\w+)*)`/
      |> Regex.scan(@readme)
      |> Enum.map(fn [_, name] -> Module.concat([name]) end)
      |> Enum.uniq()

    missing = Enum.reject(named, &Code.ensure_loaded?/1)

    assert missing == [], "the README names modules that do not exist: #{inspect(missing)}"
  end

  test "it only tells you to write public names" do
    # A README that reaches past the facade teaches every reader to.
    internal =
      ~r/`(Atelier(?:\.\w+)*)`/
      |> Regex.scan(@readme)
      |> Enum.map(fn [_, name] -> Module.concat([name]) end)
      |> Enum.uniq()
      |> Enum.reject(&Atelier.API.public?/1)

    assert internal == [],
           "the README points at library internals: #{inspect(internal)}"
  end

  test "every migration example shows the current version" do
    # The README was covered and the `Atelier` moduledoc was not, so the module
    # page a newcomer starts on drifted eleven versions behind — telling them
    # to build a database the library had long since moved past.
    {:docs_v1, _, _, _, %{"en" => facade}, _, _} = Code.fetch_docs(Atelier)

    for {where, text} <- [{"README.md", @readme}, {"the Atelier moduledoc", facade}],
        [_, shown] <- Regex.scan(~r/Atelier\.migrate\(to: (\d+)\)/, text) do
      assert String.to_integer(shown) == Atelier.current_migration_version(),
             "#{where} pins migration v#{shown}; the package ships " <>
               "v#{Atelier.current_migration_version()}"
    end
  end

  test "the mix tasks it lists are tasks that exist" do
    listed =
      ~r/^mix (atelier\.\w+)/m
      |> Regex.scan(@readme)
      |> Enum.map(fn [_, task] -> task end)
      |> Enum.uniq()

    assert listed != [], "no mix tasks found in the README"

    for task <- listed do
      assert Mix.Task.get(task), "the README lists `mix #{task}`, which does not exist"
    end
  end
end

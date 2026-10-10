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

  It lives here because the README and `docs/` are this repository's files. That
  means the modules it names are not all loadable — `Atelier.Router` is
  `atelier_web`'s, the two adapters are their own packages' — so a name that
  will not load is accepted when `Atelier.API` publishes it, and rejected
  otherwise. That is not a weaker check moved sideways: `Atelier.API` is the
  list a name has to be *added* to, and each sibling repository's boundary test
  fails when a name on it does not resolve there.
  """

  use ExUnit.Case, async: true

  @readme File.read!(Path.expand("../../README.md", __DIR__))
  @external_resource Path.expand("../../README.md", __DIR__)

  test "every config key it names is one the library reads" do
    known =
      ~w(repo pubsub runtime tools middleware tool_registry middleware_registry context_registry spend
         correlation endpoint live_socket_js environment_label req_options
         quarantine_flips quarantine_max_age_days cassette_cadence budget_cap
         transfer_key transfer_read_only secret_key
         correlation_links capture sample_rate redact retention_days only_kinds
         only_correlation collector_high_water assistant files providers
         store runner_keys runner_key_verifier blobs max_file_bytes definition_ttl sync_interval
         stream_socket stream_fallback stream_buffer stream_result_bytes stream_rate_limit)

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

  @docs Path.expand("../../docs", __DIR__)

  # Documents that describe a system that does not exist yet. The checks below
  # read every other file in `docs/` as a claim about the code as it stands, and
  # a plan is not that — it names modules on purpose before they are written.
  @planning ~w(packaging-plans.md development-plan.md runner-streaming-plan.md sqlite-plan.md)

  defp current_docs do
    @docs
    |> Path.join("*.md")
    |> Path.wildcard()
    |> Enum.reject(&(Path.basename(&1) in @planning))
  end

  # The namespaces the sibling repositories own. `docs/onboarding.md` maps the
  # whole product, internals included, so it names modules this build cannot
  # load — and a check that failed on those would only teach somebody to delete
  # the map. Each of these repositories runs this same check over its own
  # sources; nothing here is unchecked, it is checked somewhere else.
  @elsewhere [
    "Elixir.Atelier.Web.",
    "Elixir.Atelier.Runtime.Sagents",
    "Elixir.Atelier.Runtime.LangChain"
  ]

  # Loadable in this build, declared public by `Atelier.API` — which means a
  # sibling repository ships it and that repository's boundary test asserts it
  # exists — or in a namespace one of them owns.
  defp known?(module) do
    Code.ensure_loaded?(module) or Atelier.API.public?(module) or
      String.starts_with?(Atom.to_string(module), @elsewhere)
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
        |> Enum.reject(&known?/1)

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
          # A module a sibling repository ships cannot be asked what functions
          # it has from here. The module itself is still checked, above.
          if Code.ensure_loaded?(module) do
            Enum.any?(module.__info__(:functions), fn {name, _arity} -> name == fun end)
          else
            Atelier.API.public?(module)
          end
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

    missing = Enum.reject(named, &known?/1)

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

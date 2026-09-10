defmodule Atelier.Bundle.Snapshot do
  @moduledoc """
  A bundle read out of a database.

  The other way in to the same format: `Atelier.Bundle.encode/2` builds one from
  definitions a host holds in memory, and this builds one from what is stored.
  Both write identical bytes for identical content, so an import cannot tell
  which produced the file.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Bundle
  alias Atelier.Chains
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Middleware
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Tools

  @doc """
  Everything stored, or a part of it.

  Two independent ways to narrow it:

    * **By section** — `:agents`, `:chains`, `:tools`, `:middleware`, `:cases`,
      each a boolean. Naming any as true takes only those; naming some as false
      takes everything else.
    * **By key** — `:agent` and `:chain`, a key or a list of them. One agent
      travelling on its own is a first-class thing, and so is one chain.

  Plus `:label` and `:environment` for the header.

  ## What a key filter drags along

  A chain's steps name agents, and a chain that arrived without them would land
  as steps pointing at nothing. So `:chain` brings each step's agent — at the
  **version that step pinned**, which is what that chain was actually running,
  not whatever is live now. See `step_agents/1` for what that does to the pins.

  A definition names its tools and middleware as strings, resolved through the
  host's registries at publish time. A one-agent bundle whose contracts stayed
  behind imports fine and then cannot be published, so a key filter narrows
  those sections to the contracts the chosen definitions actually name rather
  than dropping them.
  """
  @spec take(keyword()) :: String.t()
  def take(opts \\ []) do
    wanted = wanted(opts)
    picked = picked(opts)

    chains = if :chains in wanted, do: chains(picked), else: []
    {chains, from_steps} = if :agents in wanted, do: step_agents(chains), else: {chains, []}
    agents = if :agents in wanted, do: agents(picked, from_steps), else: []

    named = named_contracts(agents)

    []
    |> put(wanted, :agents, fn -> agents end)
    |> put(wanted, :chains, fn -> chains end)
    |> put(wanted, :tools, fn -> tools(picked, named) end)
    |> put(wanted, :middleware, fn -> middleware(picked, named) end)
    |> put(wanted, :cases, fn -> cases(picked, agents, chains) end)
    |> Bundle.encode(opts)
  end

  # `nil` means "no key filter" — everything. A list, even an empty one, means a
  # filter was given, so nothing matches by default.
  defp picked(opts) do
    agents = list_opt(opts, :agent)
    chains = list_opt(opts, :chain)

    if is_nil(agents) and is_nil(chains), do: :all, else: %{agents: agents, chains: chains}
  end

  defp list_opt(opts, key) do
    case Keyword.get(opts, key) do
      nil -> nil
      value when is_binary(value) -> [value]
      value when is_list(value) -> value
    end
  end

  defp wanted?(:all, _kind, _key), do: true
  defp wanted?(%{} = picked, kind, key), do: key in (Map.get(picked, kind) || [])

  # Naming a section as true takes only the sections named true. Naming one only
  # as false — `--no-cases` — means everything except it, which is the reading
  # somebody typing that expects and the opposite of what "only the true ones"
  # would give them: nothing at all.
  defp wanted(opts) do
    sections = [:agents, :chains, :tools, :middleware, :cases]

    case Enum.filter(sections, &(Keyword.get(opts, &1) == true)) do
      [] -> Enum.reject(sections, &(Keyword.get(opts, &1) == false))
      affirmed -> affirmed
    end
  end

  defp put(parts, wanted, section, read) do
    if section in wanted, do: Keyword.put(parts, section, read.()), else: parts
  end

  # The live definition of each agent. A draft is somebody's work in progress
  # and does not belong in something another database will treat as published.
  #
  # `borrowed` is what a chain's steps pinned, which is not necessarily what is
  # live — those win, because a chain that travels with its agents' current
  # prompts is not the chain that was running.
  defp agents(picked, borrowed) do
    from_agents =
      for agent <- Definitions.list_agents(),
          wanted?(picked, :agents, agent.key),
          {:ok, definition, _version} <- [Definitions.active_definition(agent.key)] do
        row(definition)
      end

    pinned = Map.new(borrowed, &{&1["definition"]["agent_key"], &1})

    from_agents
    |> Enum.reject(&Map.has_key?(pinned, &1["definition"]["agent_key"]))
    |> Enum.concat(borrowed)
    |> Enum.sort_by(& &1["definition"]["agent_key"])
  end

  defp row(definition) do
    %{
      "definition" => Definition.to_map(definition),
      "content_hash" => Definition.content_hash(definition)
    }
  end

  defp chains(picked) do
    for chain <- Chains.list(),
        wanted?(picked, :chains, chain.key),
        version = Chains.active_version(chain.key),
        version != nil do
      %{
        "key" => chain.key,
        "name" => chain.name,
        "description" => chain.description,
        "steps" => version.steps,
        "content_hash" => version.content_hash
      }
    end
  end

  @doc false
  # The agents a chain's steps name, at the version each step pinned.
  #
  # The pins are rewritten to 1 on the way out, because a bundle carries **one**
  # version of each agent and an import writes it as version 1. A step still
  # saying `agent_version: 7` would land pointing at a version the target
  # database does not have. A step that follows live keeps following live.
  #
  # The caveat, which is real: importing into a database that *already* has
  # these agents skips them, so the chain's steps then point at that database's
  # version 1 rather than at the content in this file. The import result names
  # every agent it skipped, which is where you see that happen.
  def step_agents(chains) do
    Enum.map_reduce(chains, [], fn chain, acc ->
      {steps, borrowed} = Enum.map_reduce(chain["steps"], acc, &pin_step/2)
      {%{chain | "steps" => steps}, borrowed}
    end)
    |> then(fn {chains, borrowed} ->
      {chains, Enum.uniq_by(borrowed, & &1["definition"]["agent_key"])}
    end)
  end

  defp pin_step(%{"agent_version" => nil} = step, acc), do: {step, acc}

  defp pin_step(step, acc) do
    key = step["agent_key"]

    case Definitions.get_version(key, step["agent_version"]) do
      %{definition: definition} ->
        case Definition.from_map(definition) do
          {:ok, parsed} -> {Map.put(step, "agent_version", 1), [row(parsed) | acc]}
          _ -> {step, acc}
        end

      # A pin to a version this database no longer has. Left as it is rather
      # than silently repointed: the chain is already wrong here, and saying so
      # on import beats carrying a different wrongness somewhere else.
      nil ->
        {step, acc}
    end
  end

  # The names the chosen definitions actually use. A definition names its tools
  # and middleware as strings, and one whose contracts stayed behind imports
  # fine and then cannot be published — the gate refuses a tool with no
  # contract. With no key filter this is unused and the whole catalogue travels.
  defp named_contracts(agents) do
    Enum.reduce(agents, %{tools: MapSet.new(), middleware: MapSet.new()}, fn row, acc ->
      definition = row["definition"]

      %{
        tools: MapSet.union(acc.tools, MapSet.new(List.wrap(definition["tools"]))),
        # Through the library's own resolution, because a stored entry may be
        # `%{"module" => "Sagents.Middleware.Summarization"}` — the shape written
        # before contracts existed — while the catalogue keys on `Summarization`.
        # Reading the key out by hand here matched neither.
        middleware:
          MapSet.union(acc.middleware, MapSet.new(Middleware.names(definition["middleware"])))
      }
    end)
  end

  defp tools(picked, named) do
    Tools.list()
    |> Enum.filter(&contract?(picked, named.tools, &1.name))
    |> Enum.map(fn contract ->
      contract
      |> Map.from_struct()
      |> Map.take([
        :name,
        :description,
        :inputs,
        :output,
        :input_schema,
        :side_effect_free,
        :sandbox_mode,
        :status,
        :version,
        :content_hash
      ])
      |> stringify()
    end)
  end

  defp contract?(:all, _named, _name), do: true
  defp contract?(%{}, named, name), do: MapSet.member?(named, name)

  defp middleware(picked, named) do
    Middleware.list()
    |> Enum.filter(&contract?(picked, named.middleware, &1.name))
    |> Enum.map(fn contract ->
      contract
      |> Map.from_struct()
      |> Map.take([
        :name,
        :description,
        :options,
        :mutates_state,
        :status,
        :version,
        :content_hash
      ])
      |> stringify()
    end)
  end

  # A case travels with its fixture inline and names its subject the way a
  # person would, because a row id means nothing in another database.
  defp cases(picked, agents, chains) do
    for subject <- subjects(picked, agents, chains), test_case <- Tests.list(subject) do
      test_case
      |> Map.from_struct()
      |> Map.take([
        :name,
        :description,
        :test_class,
        :tool_stubs,
        :assertions,
        :samples,
        :pass_threshold,
        :required
      ])
      |> stringify()
      |> Map.merge(subject_name(subject))
      |> Map.put("fixture", fixture_of(test_case))
    end
  end

  # A one-agent bundle carries that agent's cases and not everybody else's. The
  # agents and chains that ended up in the bundle are the authority, so a chain's
  # borrowed step agents bring their cases too.
  defp subjects(:all, _agents, _chains) do
    Enum.map(Definitions.list_agents(), &Subject.agent/1) ++
      Enum.map(Chains.list(), &Subject.chain/1) ++
      Enum.map(Tools.list(), &Subject.tool(&1.name))
  end

  defp subjects(%{}, agents, chains) do
    keys = MapSet.new(agents, & &1["definition"]["agent_key"])
    chain_keys = MapSet.new(chains, & &1["key"])

    for(
      agent <- Definitions.list_agents(),
      MapSet.member?(keys, agent.key),
      do: Subject.agent(agent)
    ) ++
      for(chain <- Chains.list(), MapSet.member?(chain_keys, chain.key), do: Subject.chain(chain))
  end

  defp subject_name(%Subject{kind: :agent, id: id}) do
    case Enum.find(Definitions.list_agents(), &(&1.id == id)) do
      nil -> %{}
      agent -> %{"agent_key" => agent.key}
    end
  end

  defp subject_name(%Subject{kind: :chain, id: id}) do
    case Enum.find(Chains.list(), &(&1.id == id)) do
      nil -> %{}
      chain -> %{"chain_key" => chain.key}
    end
  end

  defp subject_name(%Subject{kind: :tool, id: name}), do: %{"tool_name" => name}

  defp fixture_of(%{fixture_id: nil}), do: nil

  defp fixture_of(%{fixture_id: id}) do
    case Fixtures.get(id) do
      nil ->
        nil

      fixture ->
        %{"name" => fixture.name, "description" => fixture.description, "input" => fixture.input}
    end
  end

  defp stringify(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(%DateTime{} = at), do: DateTime.to_iso8601(at)

  defp stringify(value) when is_atom(value) and not is_boolean(value) and not is_nil(value),
    do: to_string(value)

  defp stringify(value), do: value
end

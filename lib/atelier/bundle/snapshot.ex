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
  alias Atelier.Compositions
  alias Atelier.Compositions.Topology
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

    * **By section** — `:agents`, `:compositions`, `:tools`, `:middleware`,
      `:cases`, each a boolean. Naming any as true takes only those; naming
      some as false takes everything else.
    * **By key** — `:agent` and `:composition`, a key or a list of them. One
      agent travelling on its own is a first-class thing, and so is one
      composition.

  Plus `:label` and `:environment` for the header.

  ## What a key filter drags along

  A composition's nodes name agents, and a composition that arrived without them
  would land as nodes pointing at nothing. So `:composition` brings each node's
  agent — at the **version that node pinned**, which is what that composition
  was actually running, not whatever is live now. See `node_agents/1` for what
  that does to the pins.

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

    compositions = if :compositions in wanted, do: compositions(picked), else: []

    {compositions, from_nodes} =
      if :agents in wanted, do: node_agents(compositions), else: {compositions, []}

    agents = if :agents in wanted, do: agents(picked, from_nodes), else: []

    named = named_contracts(agents)

    []
    |> put(wanted, :agents, fn -> agents end)
    |> put(wanted, :compositions, fn -> compositions end)
    |> put(wanted, :tools, fn -> tools(picked, named) end)
    |> put(wanted, :middleware, fn -> middleware(picked, named) end)
    |> put(wanted, :cases, fn -> cases(picked, agents, compositions) end)
    |> Bundle.encode(opts)
  end

  # `nil` means "no key filter" — everything. A list, even an empty one, means a
  # filter was given, so nothing matches by default.
  defp picked(opts) do
    agents = list_opt(opts, :agent)
    compositions = list_opt(opts, :composition)

    if is_nil(agents) and is_nil(compositions),
      do: :all,
      else: %{agents: agents, compositions: compositions}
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
    sections = [:agents, :compositions, :tools, :middleware, :cases]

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
  # `borrowed` is what a composition's nodes pinned, which is not necessarily
  # what is live — those win, because a composition that travels with its
  # agents' current prompts is not the composition that was running.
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

  defp compositions(picked) do
    for composition <- Compositions.list(),
        wanted?(picked, :compositions, composition.key),
        version = Compositions.active_version(composition.key),
        version != nil do
      %{
        "key" => composition.key,
        "name" => composition.name,
        "description" => composition.description,
        "pattern" => version.pattern,
        "topology" => version.topology,
        "content_hash" => version.content_hash
      }
    end
  end

  @doc false
  # The agents a composition's nodes name, at the version each node pinned.
  #
  # The pins are rewritten to 1 on the way out, because a bundle carries **one**
  # version of each agent and an import writes it as version 1. A node still
  # saying `agent_version: 7` would land pointing at a version the target
  # database does not have. A node that follows live keeps following live.
  #
  # The caveat, which is real: importing into a database that *already* has
  # these agents skips them, so the composition's nodes then point at that
  # database's version 1 rather than at the content in this file. The import
  # result names every agent it skipped, which is where you see that happen.
  def node_agents(compositions) do
    Enum.map_reduce(compositions, [], fn composition, acc ->
      {nodes, borrowed} =
        composition["topology"]
        |> Topology.nodes()
        |> Enum.map_reduce(acc, &pin_node/2)

      {put_in(composition, ["topology", "nodes"], nodes), borrowed}
    end)
    |> then(fn {compositions, borrowed} ->
      {compositions, Enum.uniq_by(borrowed, & &1["definition"]["agent_key"])}
    end)
  end

  # A node that pins nothing follows live, and so does one that never named a
  # version at all — the second is the common case for a hand-authored
  # topology, and reading it as a pin asked the database for version nil.
  defp pin_node(node, acc) when not is_integer(:erlang.map_get("agent_version", node)),
    do: {node, acc}

  defp pin_node(node, acc) when not is_map_key(node, "agent_version"), do: {node, acc}

  defp pin_node(node, acc) do
    key = node["agent_key"]

    case Definitions.get_version(key, node["agent_version"]) do
      %{definition: definition} ->
        case Definition.from_map(definition) do
          {:ok, parsed} -> {Map.put(node, "agent_version", 1), [row(parsed) | acc]}
          _ -> {node, acc}
        end

      # A pin to a version this database no longer has. Left as it is rather
      # than silently repointed: the composition is already wrong here, and
      # saying so on import beats carrying a different wrongness somewhere else.
      nil ->
        {node, acc}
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
  defp cases(picked, agents, compositions) do
    for subject <- subjects(picked, agents, compositions), test_case <- Tests.list(subject) do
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
  # agents and compositions that ended up in the bundle are the authority, so a
  # composition's borrowed node agents bring their cases too.
  defp subjects(:all, _agents, _compositions) do
    Enum.map(Definitions.list_agents(), &Subject.agent/1) ++
      Enum.map(Compositions.list(), &Subject.composition/1) ++
      Enum.map(Tools.list(), &Subject.tool(&1.name))
  end

  defp subjects(%{}, agents, compositions) do
    keys = MapSet.new(agents, & &1["definition"]["agent_key"])
    composition_keys = MapSet.new(compositions, & &1["key"])

    for(
      agent <- Definitions.list_agents(),
      MapSet.member?(keys, agent.key),
      do: Subject.agent(agent)
    ) ++
      for(
        composition <- Compositions.list(),
        MapSet.member?(composition_keys, composition.key),
        do: Subject.composition(composition)
      )
  end

  defp subject_name(%Subject{kind: :agent, id: id}) do
    case Enum.find(Definitions.list_agents(), &(&1.id == id)) do
      nil -> %{}
      agent -> %{"agent_key" => agent.key}
    end
  end

  defp subject_name(%Subject{kind: :composition, id: id}) do
    case Enum.find(Compositions.list(), &(&1.id == id)) do
      nil -> %{}
      composition -> %{"composition_key" => composition.key}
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

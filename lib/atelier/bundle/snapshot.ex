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
  Everything stored, or the sections asked for.

  Options: `:agents`, `:chains`, `:tools`, `:middleware`, `:cases` — each a
  boolean, all true unless any is given, in which case only what is asked for.
  Plus `:label` and `:environment` for the header.
  """
  @spec take(keyword()) :: String.t()
  def take(opts \\ []) do
    wanted = wanted(opts)

    []
    |> put(wanted, :agents, &agents/0)
    |> put(wanted, :chains, &chains/0)
    |> put(wanted, :tools, &tools/0)
    |> put(wanted, :middleware, &middleware/0)
    |> put(wanted, :cases, &cases/0)
    |> Bundle.encode(opts)
  end

  defp wanted(opts) do
    sections = [:agents, :chains, :tools, :middleware, :cases]

    case Enum.filter(sections, &Keyword.has_key?(opts, &1)) do
      [] -> sections
      named -> Enum.filter(named, &Keyword.get(opts, &1))
    end
  end

  defp put(parts, wanted, section, read) do
    if section in wanted, do: Keyword.put(parts, section, read.()), else: parts
  end

  # The live definition of every agent. A draft is somebody's work in progress
  # and does not belong in something another database will treat as published.
  defp agents do
    for agent <- Definitions.list_agents(),
        {:ok, definition, _version} <- [Definitions.active_definition(agent.key)] do
      %{
        "definition" => Definition.to_map(definition),
        "content_hash" => Definition.content_hash(definition)
      }
    end
  end

  defp chains do
    for chain <- Chains.list(), version = Chains.active_version(chain.key), version != nil do
      %{
        "key" => chain.key,
        "name" => chain.name,
        "description" => chain.description,
        "steps" => version.steps,
        "content_hash" => version.content_hash
      }
    end
  end

  defp tools do
    Enum.map(Tools.list(), fn contract ->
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

  defp middleware do
    Enum.map(Middleware.list(), fn contract ->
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
  defp cases do
    for subject <- subjects(), test_case <- Tests.list(subject) do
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

  defp subjects do
    Enum.map(Definitions.list_agents(), &Subject.agent/1) ++
      Enum.map(Chains.list(), &Subject.chain/1) ++
      Enum.map(Tools.list(), &Subject.tool(&1.name))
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

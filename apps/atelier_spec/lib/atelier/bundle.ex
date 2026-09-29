defmodule Atelier.Bundle do
  @moduledoc """
  Everything Atelier stores, as one file: agents, compositions, tool contracts,
  middleware contracts, fixtures and test cases.

  One format, four directions. It is what `Atelier.export_bundle/1` writes and
  `Atelier.import_bundle/2` reads, what a migration seeds a fresh database
  from, and what a host builds its own backup, restore or promotion on. The
  wire format `Atelier.Transfer` moves one definition over is a subset of the
  same shapes, so a definition means the same thing however it travelled.

  ## Partial by design

  A bundle holds whatever it holds. One agent, one composition, the lot — restoring a
  database and handing somebody a single agent are the same operation at
  different sizes, and a format that insisted on completeness would make the
  second impossible. Import writes the sections that are present and reports
  what it wrote.

  ## Frozen, when it is an import

  A bundle a migration reads must never be regenerated. Two people setting up
  months apart would then build different databases from the same commit, which
  is the failure the migration exists to prevent. `frozen_at` is a header, not
  part of the content, so it does not disturb the hash of what the bundle is
  about.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Export

  @format_version 1

  @sections ~w(agents compositions tools middleware fixtures cases)

  # The first thing in the file, for the person who opened it because they
  # wanted to change a prompt. Editing here changes nothing that runs: a
  # database that already has the agent skips it, and every environment past
  # its first boot already has it.
  @note "A snapshot of what a database held. Editing this file does not change " <>
          "any agent — an import skips an agent the database already has. Change " <>
          "prompts in the builder, where the edit goes through review."

  @doc "The bundle format this build writes."
  @spec format_version() :: pos_integer()
  def format_version, do: @format_version

  @doc "The sections a bundle may carry."
  @spec sections() :: [String.t()]
  def sections, do: @sections

  @doc """
  A bundle as deterministic JSON.

  `parts` carries any of `:agents` (definitions), `:compositions`, `:tools`,
  `:middleware`, `:fixtures` and `:cases`. Anything absent is absent from the
  file rather than present and empty, so a one-agent bundle reads as one agent.

  Options: `:environment` and `:label` for the header.
  """
  @spec encode(keyword() | map() | [Definition.t()], keyword()) :: String.t()
  def encode(parts, opts \\ [])

  # A bare list of definitions is the common case and reads better than
  # `[agents: definitions]` at every call site that has just built some.
  def encode([%Definition{} | _] = definitions, opts), do: encode([agents: definitions], opts)

  def encode(parts, opts) do
    parts = Map.new(parts, fn {k, v} -> {to_string(k), v} end)

    payload =
      @sections
      |> Enum.flat_map(fn section ->
        case Map.get(parts, section) do
          nil -> []
          [] -> []
          items -> [{section, Enum.map(items, &payload(section, &1))}]
        end
      end)
      |> Map.new()

    Export.encode_bundle(
      %{
        "kind" => "atelier_bundle",
        "format_version" => @format_version,
        "frozen_at" => Keyword.get(opts, :frozen_at, DateTime.utc_now() |> DateTime.to_iso8601()),
        "environment" => Keyword.get(opts, :environment),
        "label" => Keyword.get(opts, :label),
        "note" => Keyword.get(opts, :note, @note)
      },
      payload
    )
  end

  @doc """
  Read a bundle back.

  Refuses a format this build does not know, rather than importing something
  half-understood: a bundle frozen by a later version of the library may hold
  sections or fields this one would silently drop.
  """
  @spec decode(String.t() | map()) :: {:ok, map()} | {:error, term()}
  def decode(contents) when is_binary(contents) do
    case Jason.decode(contents) do
      {:ok, decoded} -> decode(decoded)
      {:error, reason} -> {:error, {:unreadable, reason}}
    end
  end

  def decode(%{"kind" => "atelier_bundle", "format_version" => version} = bundle)
      when version <= @format_version,
      do: {:ok, bundle}

  def decode(%{"kind" => "atelier_bundle", "format_version" => version}),
    do: {:error, {:unsupported_format, version, @format_version}}

  def decode(%{}), do: {:error, :not_a_bundle}

  @doc "The items in one section of a decoded bundle, or `[]`."
  @spec section(map(), String.t() | atom()) :: [map()]
  def section(bundle, name), do: Map.get(bundle, to_string(name), [])

  @doc "Every section a decoded bundle actually carries, in write order."
  @spec present_sections(map()) :: [String.t()]
  def present_sections(bundle), do: Enum.filter(@sections, &(section(bundle, &1) != []))

  ## Payloads -------------------------------------------------------------------

  # A definition travels as its own map, plus the key it is filed under. The
  # content hash goes with it so an importer does not have to recompute one to
  # know whether two copies are the same thing.
  defp payload("agents", %Definition{} = definition) do
    %{
      "definition" => Definition.to_map(definition),
      "content_hash" => Definition.content_hash(definition)
    }
  end

  defp payload("agents", %{} = map), do: map

  # A composition travels as its pattern and its topology. The pattern is not
  # decoration: it is what decides whether the arrangement is legal, so a
  # bundle that carried nodes and edges without it would import a shape nothing
  # could validate.
  defp payload("compositions", %{key: key} = composition) do
    %{
      "key" => key,
      "name" => Map.get(composition, :name),
      "description" => Map.get(composition, :description),
      "pattern" => Map.get(composition, :pattern) || "chain",
      "topology" => Map.get(composition, :topology, %{}),
      "content_hash" => Map.get(composition, :content_hash)
    }
  end

  defp payload("compositions", %{} = map), do: stringify(map)

  defp payload(_section, %_{} = struct),
    do: struct |> Map.from_struct() |> drop_local() |> stringify()

  defp payload(_section, %{} = map), do: stringify(map)

  # Ids and timestamps are local bookkeeping: the same agent in another database
  # is the same agent, and carrying a row id would make it mean "this row here".
  defp drop_local(map),
    do: Map.drop(map, [:id, :inserted_at, :updated_at, :__meta__, :agent_id, :composition_id])

  defp stringify(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(%DateTime{} = at), do: DateTime.to_iso8601(at)

  defp stringify(value) when is_atom(value) and not is_boolean(value) and not is_nil(value),
    do: to_string(value)

  defp stringify(value), do: value
end

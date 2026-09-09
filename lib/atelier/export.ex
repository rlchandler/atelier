defmodule Atelier.Export do
  @moduledoc """
  Definitions and test cases as files, deterministically.

  A file that changes when nothing changed is a file people stop reading. Export
  is therefore byte-stable: keys sorted at every level, no wall-clock inside the
  hashed payload, and the same input always producing the same bytes. Re-exporting
  an unchanged definition leaves the working tree clean, which is the difference
  between a check that can live in CI and one that cries wolf.

  `Jason` encodes a plain map in whatever order the map iterates, which is an
  implementation detail — so ordering is made explicit with
  `Jason.OrderedObject` rather than hoped for.

  ## The provenance header

  Every file records where it came from and when. `fetched_at` sits *outside* the
  hashed payload deliberately: it is metadata about the copy, not about the
  content, and hashing it would defeat the whole point by making every export
  differ from the last.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Schema.TestCase
  alias Atelier.Schema.ToolContract
  alias Atelier.Tools.Variable

  @doc "A definition as deterministic JSON, with its provenance."
  @spec definition(Definition.t(), keyword()) :: String.t()
  def definition(%Definition{} = definition, opts \\ []) do
    encode(%{
      "kind" => "agent_definition",
      "provenance" => provenance(opts, Definition.content_hash(definition)),
      "definition" => Definition.to_map(definition)
    })
  end

  @doc """
  A suite of test cases as deterministic JSON.

  Options name the subject — `:agent_key`, `:tool_name`, or `:chain_key` —
  and `:fixtures` is the list the cases' fixtures are looked up in, so each
  case carries its fixture inline by name and input. A case that travels
  without its input is a case that cannot be run where it lands.
  """
  @spec test_cases([TestCase.t()], keyword()) :: String.t()
  def test_cases(cases, opts \\ []) when is_list(cases) do
    fixtures = Map.new(Keyword.get(opts, :fixtures, []), &{&1.id, &1})
    payload = Enum.map(cases, &case_payload(&1, fixtures))

    %{
      "kind" => "test_cases",
      "provenance" => provenance(opts, Definition.content_hash(%{"cases" => payload})),
      "cases" => payload
    }
    |> put_subject(opts)
    |> encode()
  end

  defp put_subject(map, opts) do
    cond do
      opts[:agent_key] -> Map.put(map, "agent_key", opts[:agent_key])
      opts[:tool_name] -> Map.put(map, "tool_name", opts[:tool_name])
      opts[:chain_key] -> Map.put(map, "chain_key", opts[:chain_key])
      true -> map
    end
  end

  @doc """
  Tool contracts as deterministic JSON.

  Contracts ship with definitions because a definition naming a tool is only
  meaningful next to what that tool claims to be. This is also the seed for a
  fresh database: implementations live in code, contracts live here.
  """
  @spec tool_contracts([struct()], keyword()) :: String.t()
  def tool_contracts(contracts, opts \\ []) when is_list(contracts) do
    payload =
      Enum.map(contracts, fn contract ->
        %{
          "name" => contract.name,
          "description" => contract.description,
          "inputs" => Enum.map(ToolContract.variables(contract), &Variable.to_map/1),
          "output" => contract.output,
          "input_schema" => contract.input_schema,
          "side_effect_free" => contract.side_effect_free,
          "sandbox_mode" => contract.sandbox_mode
        }
      end)

    encode(%{
      "kind" => "agent_tool_contracts",
      "provenance" => provenance(opts, Definition.content_hash(%{"contracts" => payload})),
      "contracts" => payload
    })
  end

  @doc false
  # The deterministic encoder, for `Atelier.Bundle` — same sorting, same
  # trailing newline, so a bundle and an export are the same kind of artifact.
  @spec encode_bundle(map(), map()) :: String.t()
  def encode_bundle(header, payload) when is_map(header) and is_map(payload) do
    header
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
    |> Map.merge(payload)
    |> encode()
  end

  @doc "Read an exported file back."
  @spec decode(String.t()) :: {:ok, map()} | {:error, term()}
  def decode(contents) when is_binary(contents), do: Jason.decode(contents)

  @doc """
  Whether two exports differ in content, ignoring the provenance header.

  `fetched_at` moves on every export by design, so comparing whole files would
  report a change every time. This compares what the file is *about*.
  """
  @spec changed?(String.t(), String.t()) :: boolean()
  def changed?(before_text, after_text) do
    content_of(before_text) != content_of(after_text)
  end

  defp content_of(text) do
    case decode(text) do
      {:ok, decoded} -> Map.drop(decoded, ["provenance"])
      _ -> text
    end
  end

  # Only the fields that describe the case. Ids, timestamps, and quarantine state
  # are local bookkeeping: a case means the same thing in another checkout, and
  # exporting a row id would make it mean "this row here". The fixture goes
  # along by name and input, for the same reason.
  defp case_payload(%TestCase{} = test_case, fixtures) do
    %{
      "name" => test_case.name,
      "description" => test_case.description,
      "test_class" => test_case.test_class,
      "tool_stubs" => test_case.tool_stubs || %{},
      "assertions" => test_case.assertions,
      "samples" => test_case.samples,
      "pass_threshold" => test_case.pass_threshold,
      "required" => test_case.required,
      "fixture" => fixture_payload(Map.get(fixtures, test_case.fixture_id))
    }
  end

  defp fixture_payload(nil), do: nil

  defp fixture_payload(fixture) do
    %{"name" => fixture.name, "description" => fixture.description, "input" => fixture.input}
  end

  defp provenance(opts, hash) do
    %{
      "environment" => Keyword.get(opts, :environment),
      "version" => Keyword.get(opts, :version),
      "content_hash" => hash,
      # Outside the hash on purpose — see the moduledoc.
      "fetched_at" => opts |> Keyword.get(:fetched_at) |> stamp()
    }
  end

  defp stamp(nil), do: nil
  defp stamp(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp stamp(other), do: to_string(other)

  defp encode(value) do
    value
    |> ordered()
    |> Jason.encode!(pretty: true)
    |> Kernel.<>("\n")
  end

  # Sorted at every level. A map's iteration order is an implementation detail,
  # and a file whose bytes depend on one is a file that changes for no reason.
  defp ordered(map) when is_map(map) and not is_struct(map) do
    %Jason.OrderedObject{
      values:
        map |> Enum.map(fn {k, v} -> {to_string(k), ordered(v)} end) |> Enum.sort_by(&elem(&1, 0))
    }
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(other), do: other
end

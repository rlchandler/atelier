defmodule Atelier.Export do
  @moduledoc """
  The deterministic encoder every artifact this library writes goes through.

  A file that changes when nothing changed is a file people stop reading. So the
  bytes are stable: keys sorted at every level, no wall-clock inside the hashed
  payload, and the same input always producing the same bytes. Re-taking an
  unchanged snapshot leaves the working tree clean, which is the difference
  between a check that can live in CI and one that cries wolf.

  `Jason` encodes a plain map in whatever order the map iterates, which is an
  implementation detail — so ordering is made explicit with
  `Jason.OrderedObject` rather than hoped for.

  ## The header

  Every artifact records where it came from and when. That stamp sits *outside*
  the hashed payload deliberately: it is metadata about the copy, not about the
  content, and hashing it would defeat the whole point by making every write
  differ from the last. `changed?/2` drops it for the same reason.

  Internal. The public API is `Atelier`; `Atelier.Bundle` is what calls this.
  """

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
  Whether two artifacts differ in content, ignoring their headers.

  The stamp moves on every write by design, so comparing whole files would
  report a change every time. This compares what the file is *about*.
  """
  @spec changed?(String.t(), String.t()) :: boolean()
  def changed?(before_text, after_text) do
    content_of(before_text) != content_of(after_text)
  end

  # Two header shapes: a bundle spells its header at the top level, and the
  # older per-file exports nested theirs under "provenance". Both are dropped,
  # because a file written by an earlier build must still compare.
  @header ~w(provenance frozen_at environment label note)

  defp content_of(text) do
    case decode(text) do
      {:ok, decoded} -> Map.drop(decoded, @header)
      _ -> text
    end
  end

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

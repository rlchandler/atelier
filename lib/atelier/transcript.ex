defmodule Atelier.Transcript do
  @moduledoc """
  Reading a stored conversation, whatever shape its content was stored in.

  A message's content reaches this library in several shapes and all of them
  are legitimate: a plain string from a hand-written fixture, a list of
  content parts from a captured turn, a structured term a tool returned. Every
  screen, surface and assertion that wants to show or match *what was said*
  needs the same answer from all three, so the answer lives here rather than
  next to whichever caller needed it first.

  This is deliberately not framework-aware. It reads the JSON-shaped messages
  this library stores; turning a framework's own message structs into that
  shape is an adapter's job, and an adapter is where that knowledge belongs.

  Internal. The public API is `Atelier`.
  """

  @doc """
  The text of a message's content, whatever shape it was stored in: a string,
  a list of content parts, or something structured a tool returned.

  Parts that carry no text — an image, a framework's own annotations — come
  back as nothing rather than as their inspected form, because this is read by
  a person. A term that is not a message at all falls back to its JSON, which
  is at least honest about being data.
  """
  @spec text_of(term()) :: String.t()
  def text_of(nil), do: ""
  def text_of(text) when is_binary(text), do: text

  def text_of(parts) when is_list(parts) do
    parts
    |> Enum.map(&part_text/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  def text_of(other), do: Jason.encode!(other)

  defp part_text(%{"type" => "text", "content" => text}) when is_binary(text), do: text
  defp part_text(%{"type" => _other}), do: ""
  defp part_text(%{"content" => text}) when is_binary(text), do: text
  defp part_text(text) when is_binary(text), do: text
  defp part_text(_), do: ""
end

defmodule Atelier.Traces.PayloadFormatter do
  @moduledoc """
  Renders a captured payload for human reading.

  ## The problem this solves

  The stored data is fine — a captured system prompt has real newlines in the
  database. `Jason.encode(pretty: true)` escapes them to `\\n` and quotes to
  `\\"` because that is what valid JSON requires; pretty-printing indents
  *structure* and never touches string *contents*. The result is a wall of
  `\\n` where a prompt should be.

  So this is a renderer, not a data fix. It keeps JSON's shape but renders
  strings the way a person needs to read them:

    * multi-line strings become indented blocks, unquoted
    * short single-line strings stay inline and quoted, so structure stays legible
    * a string that is *itself* JSON — tool arguments usually are — is parsed and
      formatted recursively rather than shown as one long escaped line

  ## Deliberately not valid JSON

  The output cannot be pasted back into a JSON parser, which is the point: it is
  optimised for reading. Anything that needs the real payload (debugging a
  provider request, filing a bug) must use the raw view — see `raw/1` — so this
  doesn't trade one debugging problem for another.
  """

  # Strings longer than this, or containing a newline, render as a block.
  @inline_limit 60

  # Hard ceiling so a pathological payload can't hang the renderer or the browser.
  @max_depth 12

  @doc """
  Format a payload for display.

  A binary that is *itself* JSON (a whole tool-arguments blob arrives this way) is
  parsed and rendered structurally; any other binary passes through as-is. Non-
  binaries are always rendered structurally.
  """
  @spec format(term()) :: String.t()
  def format(value) when is_binary(value) do
    case embedded_json(value) do
      {:ok, decoded} -> decoded |> render(0) |> String.trim_trailing()
      :error -> value
    end
  end

  def format(value), do: value |> render(0) |> String.trim_trailing()

  @doc """
  The payload as real, parseable JSON — the escape hatch behind a "copy as JSON"
  or raw toggle.
  """
  @spec raw(term()) :: String.t()
  def raw(value) when is_binary(value), do: value

  def raw(value) do
    case Jason.encode(value, pretty: true) do
      {:ok, json} -> json
      _ -> inspect(value, pretty: true, limit: :infinity)
    end
  end

  # ---------------------------------------------------------------------------
  # Rendering
  # ---------------------------------------------------------------------------

  defp render(_value, depth) when depth > @max_depth, do: "…"

  defp render(value, _depth) when is_nil(value), do: "null"
  defp render(value, _depth) when is_boolean(value), do: to_string(value)
  defp render(value, _depth) when is_number(value), do: to_string(value)
  defp render(value, _depth) when is_atom(value), do: to_string(value)

  defp render(value, depth) when is_binary(value), do: render_string(value, depth)

  defp render(%DateTime{} = value, _depth), do: DateTime.to_iso8601(value)
  defp render(%NaiveDateTime{} = value, _depth), do: NaiveDateTime.to_iso8601(value)

  defp render(value, depth) when is_map(value) and not is_struct(value) do
    case Enum.to_list(value) do
      [] ->
        "{}"

      pairs ->
        pairs
        |> Enum.sort_by(fn {key, _} -> sort_key(key) end)
        |> Enum.map_join("\n", fn {key, val} -> render_pair(key, val, depth) end)
    end
  end

  defp render([], _depth), do: "[]"

  # The bullet shares the first line of its item rather than sitting alone above
  # it. A dash on its own line costs an indent level per nesting step, and
  # captured payloads nest deeply (messages → content parts → embedded JSON) —
  # deep enough that the runaway indentation ate the horizontal space the layout
  # work is meant to protect.
  defp render(value, depth) when is_list(value) do
    items =
      Enum.map_join(value, "\n", fn item ->
        item
        |> render(depth + 1)
        |> bulletize(depth)
      end)

    "\n" <> items
  end

  defp render(value, _depth), do: inspect(value)

  defp render_pair(key, value, depth) do
    label = indent(depth) <> to_string(key) <> ":"
    rendered = render(value, depth + 1)

    cond do
      # A list already starts with its own newline.
      String.starts_with?(rendered, "\n") -> label <> rendered
      is_map(value) and not is_struct(value) and map_size(value) > 0 -> label <> "\n" <> rendered
      multiline?(rendered) -> label <> "\n" <> reindent(rendered, depth + 1)
      true -> label <> " " <> rendered
    end
  end

  # A string that is itself JSON gets unwrapped and formatted — tool arguments
  # arrive this way, and showing them as one escaped line defeats the purpose.
  defp render_string(value, depth) do
    case embedded_json(value) do
      {:ok, decoded} -> render(decoded, depth)
      :error -> render_plain_string(value, depth)
    end
  end

  defp render_plain_string(value, _depth) do
    cond do
      String.contains?(value, "\n") -> String.trim_trailing(value)
      String.length(value) > @inline_limit -> value
      true -> ~s("#{value}")
    end
  end

  defp embedded_json(value) do
    trimmed = String.trim(value)

    # Only bother when it looks like a JSON object or array — a bare number or
    # `true` is a legitimate string and shouldn't be silently retyped.
    if String.starts_with?(trimmed, ["{", "["]) do
      case Jason.decode(trimmed) do
        {:ok, decoded} when is_map(decoded) or is_list(decoded) -> {:ok, decoded}
        _ -> :error
      end
    else
      :error
    end
  end

  # Keys that orient the reader come first; the rest stay alphabetical so the
  # output is stable between renders.
  @priority ~w(provider model params system messages tools name call_id arguments
               content response request result error status)
  defp sort_key(key) do
    key = to_string(key)

    case Enum.find_index(@priority, &(&1 == key)) do
      nil -> {1, key}
      position -> {0, position}
    end
  end

  # Turn a rendered item into a bulleted one, reusing the first line for the
  # dash so nesting costs one level rather than two.
  defp bulletize(rendered, depth) do
    bullet = indent(depth) <> "- "

    case String.split(rendered, "\n", parts: 2) do
      [""] -> bullet
      [single] -> bullet <> String.trim_leading(single)
      [first, rest] -> bullet <> String.trim_leading(first) <> "\n" <> rest
    end
  end

  defp multiline?(value), do: String.contains?(value, "\n")

  defp indent(depth), do: String.duplicate("  ", depth)

  defp reindent(value, depth) do
    prefix = indent(depth)

    value
    |> String.split("\n")
    |> Enum.map_join("\n", fn
      "" -> ""
      line -> prefix <> line
    end)
  end
end

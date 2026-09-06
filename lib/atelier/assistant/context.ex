defmodule Atelier.Assistant.Context do
  @moduledoc """
  The page, as text the model can read, within a budget.

  Surfaces build their context from these: a heading, a labelled block, a
  list. `fit/2` is the budget — a long prompt plus a long fixture plus a run
  transcript is more than a turn should carry, so the text is cut from the
  end and says so, and a surface that still has too much offers a read tool
  instead of inlining.

  Internal. The public API is `Atelier`.
  """

  @default_budget 24_000

  @doc "Cut `text` to `budget` characters, marking the cut."
  @spec fit(String.t(), pos_integer()) :: String.t()
  def fit(text, budget \\ @default_budget) when is_binary(text) do
    if String.length(text) <= budget do
      text
    else
      String.slice(text, 0, budget) <>
        "\n\n[… cut here: the page is longer than the assistant is shown. Ask for a part by name.]"
    end
  end

  @doc "A titled block, skipped when empty."
  @spec block(String.t(), term()) :: String.t()
  def block(_title, nil), do: ""
  def block(_title, ""), do: ""
  def block(_title, []), do: ""

  def block(title, text) when is_binary(text), do: "## #{title}\n\n#{text}\n\n"

  def block(title, items) when is_list(items),
    do: "## #{title}\n\n" <> Enum.map_join(items, "\n", &"- #{&1}") <> "\n\n"

  def block(title, other), do: block(title, inspect(other, pretty: true, limit: 200))

  @doc "A definition, as the assistant should read it."
  @spec definition(Atelier.Definition.t() | nil) :: String.t()
  def definition(nil), do: "(no definition)"

  def definition(%Atelier.Definition{} = d) do
    model = d.model || %{}

    """
    key: #{d.agent_key}
    model: #{model["provider"]}/#{model["model"]}#{if model["temperature"], do: " · temperature #{model["temperature"]}"}
    tools: #{names(d.tools)}
    middleware: #{d.middleware |> List.wrap() |> Enum.map(&middleware_name/1) |> names()}
    context variables: #{d.context_variables |> List.wrap() |> Enum.map(&variable/1) |> names()}

    system prompt:
    #{fence(d.system_prompt)}
    """
  end

  defp variable(%{name: name, required: required}), do: "#{name}#{if required, do: " (required)"}"
  defp variable(other), do: inspect(other)

  defp middleware_name(%{"name" => name}), do: name
  defp middleware_name(%{name: name}), do: name
  defp middleware_name(name) when is_binary(name), do: name
  defp middleware_name(other), do: inspect(other)

  defp names([]), do: "none"
  defp names(list), do: Enum.join(list, ", ")

  @doc "Text in a fence, so a prompt's own markdown does not leak into the briefing."
  @spec fence(String.t() | nil) :: String.t()
  def fence(nil), do: "```\n```"
  def fence(text), do: "```\n#{text}\n```"

  @doc "A conversation's messages, one line each, tool calls and results included."
  @spec messages([map()] | nil) :: String.t()
  def messages(nil), do: "(none)"
  def messages([]), do: "(none)"

  def messages(messages) do
    Enum.map_join(messages, "\n", fn m ->
      role = m["role"] || "user"
      text = Atelier.Web.Testing.Messages.text_of(m["content"])

      calls =
        m["tool_calls"]
        |> List.wrap()
        |> Enum.map(&"→ #{&1["name"]}(#{Jason.encode!(&1["arguments"] || %{})})")

      results =
        m["tool_results"]
        |> List.wrap()
        |> Enum.map(&"← #{&1["name"]}: #{Atelier.Web.Testing.Messages.text_of(&1["content"])}")

      Enum.join(["#{role}: #{text}" | calls ++ results], "\n")
    end)
  end

  @doc "A JSON-safe value, pretty, for the model."
  @spec json(term()) :: String.t()
  def json(value) do
    case Jason.encode(value, pretty: true) do
      {:ok, text} -> text
      _ -> inspect(value, pretty: true)
    end
  end
end

defmodule Atelier.Web.Testing.Stubs do
  @moduledoc """
  What each tool returns when a run does not execute it: one box per tool
  the agent offers, holding the reply.

  The box takes the reply as the tool would give it. Text that parses as
  JSON is kept as that value, so a tool that returns a map returns a map;
  anything else is the string it is. A blank box means the tool is not
  stubbed, and a run that calls it says so rather than inventing an answer.

  Used by the run dialog and the case form, so a stub written for a case
  and one typed for a single run mean the same thing.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  @doc "Fold `stubs[tool]` params into the current boxes."
  @spec from_params(map() | nil, map()) :: map()
  def from_params(%{} = params, current), do: Map.merge(current || %{}, params)
  def from_params(_params, current), do: current || %{}

  @doc "The boxes' text as `%{tool => reply}`, blank boxes left out."
  @spec decode(map()) :: %{String.t() => term()}
  def decode(boxes) when is_map(boxes) do
    boxes
    |> Enum.reject(fn {_tool, raw} -> String.trim(raw || "") == "" end)
    |> Map.new(fn {tool, raw} -> {tool, value(String.trim(raw))} end)
  end

  def decode(_), do: %{}

  defp value(text) do
    case Jason.decode(text) do
      {:ok, decoded} -> decoded
      {:error, _} -> text
    end
  end

  @doc "Stored stubs as box text: a string as itself, anything else as JSON."
  @spec to_boxes(map() | nil) :: map()
  def to_boxes(%{} = stubs) do
    Map.new(stubs, fn
      {tool, value} when is_binary(value) -> {tool, value}
      {tool, value} -> {tool, Jason.encode!(value)}
    end)
  end

  def to_boxes(_), do: %{}

  attr(:tools, :list, required: true, doc: "tool names, or maps with :name and :description")
  attr(:boxes, :map, required: true)

  def stub_fields(assigns) do
    ~H"""
    <p :if={@tools == []} class="ab-empty">This agent offers no tools, so there is nothing to stub.</p>
    <dl :if={@tools != []} class="ab-kv">
      <%= for tool <- @tools, name = tool_name(tool) do %>
        <dt>
          <span class="ab-mono">{name}</span>
        </dt>
        <dd>
          <textarea name={"stubs[#{name}]"} rows="2" placeholder="What the tool returns — text, or JSON for a structured reply">{Map.get(@boxes, name, "")}</textarea>
          <div :if={tool_description(tool)} class="ab-desc">{tool_description(tool)}</div>
        </dd>
      <% end %>
    </dl>
    """
  end

  defp tool_name(name) when is_binary(name), do: name
  defp tool_name(%{name: name}), do: name

  defp tool_description(%{description: description}), do: description
  defp tool_description(_), do: nil
end

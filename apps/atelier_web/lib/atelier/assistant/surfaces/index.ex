defmodule Atelier.Assistant.Surfaces.Index do
  @moduledoc """
  The agent index: which agent does what.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "the agent index"

  @impl true
  def context(assigns) do
    Context.block(
      "Agents (key · name · description)",
      Enum.map(assigns[:agents] || [], &"#{&1.key} · #{&1.name || ""} · #{&1.description || ""}")
    )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool("read_agent", "An agent's live definition, by `key`.", ["key"], :read, fn args,
                                                                                             _env ->
        case Atelier.Definitions.active_definition(args["key"] || "") do
          {:ok, definition, _} -> {:ok, Context.definition(definition)}
          _ -> {:error, "no live definition under #{inspect(args["key"])}"}
        end
      end)
    ]
  end
end

defmodule Atelier.Assistant.Surfaces.Contract do
  @moduledoc """
  A tool contract's form: the description the model reads, the inputs it
  takes, the output it gives — from what the implementation declares.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "a tool contract's form"

  @impl true
  def context(assigns) do
    fields = assigns[:fields] || %{}
    name = fields["name"] || ""

    Context.block(
      "The contract form",
      "name: #{name}\ndescription: #{fields["description"]}\nside effect free: #{fields["side_effect_free"]}\nsandbox: #{fields["sandbox_mode"]}"
    ) <>
      Context.block(
        "Inputs (name · type · required · description)",
        Enum.map(
          assigns[:draft_inputs] || [],
          &"#{&1["name"]} · #{&1["type"]} · #{&1["required"]} · #{&1["description"]}"
        )
      ) <>
      Context.block("Output", Context.json(assigns[:draft_output])) <>
      Context.block(
        "What the implementation declares",
        name != "" && Context.json(Atelier.Tools.declaration(name))
      )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "set_description",
        "Set the contract's `description` — the model reads it to decide when to call the tool.",
        ["description"],
        :apply,
        fn args, _ -> {:apply, {:set_description, args["description"]}} end
      ),
      Surface.tool(
        "set_inputs",
        "Replace the inputs: `inputs`, a list of {name, type (string|integer|number|boolean|object|array), description, required (true|false)}.",
        %{
          "type" => "object",
          "properties" => %{"inputs" => %{"type" => "array", "items" => %{"type" => "object"}}},
          "required" => ["inputs"]
        },
        :apply,
        fn args, _ -> {:apply, {:set_inputs, List.wrap(args["inputs"])}} end
      ),
      Surface.tool(
        "set_output",
        "Set the output: `type` and `description`.",
        ["type", "description"],
        :apply,
        fn args, _ -> {:apply, {:set_output, args}} end
      )
    ]
  end
end

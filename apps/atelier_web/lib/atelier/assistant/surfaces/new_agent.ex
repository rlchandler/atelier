defmodule Atelier.Assistant.Surfaces.NewAgent do
  @moduledoc """
  The new-agent form: a prompt from a description of the job, a key, a model.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "the new agent form"

  @impl true
  def context(assigns) do
    form = assigns[:form] || %{}

    Context.block(
      "The form",
      "key: #{form["key"]}\nname: #{form["name"]}\ndescription: #{form["description"]}\nmodel: #{form["provider"]}/#{form["model"]}\n\nprompt:\n#{Context.fence(form["system_prompt"])}"
    ) <>
      Context.block(
        "Keys",
        "lower case, starting with a letter or digit, with _ . : - inside; a namespace:name shape like support:triage reads well"
      )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "set_prompt",
        "Put `prompt` on the form — the whole system prompt.",
        ["prompt"],
        :apply,
        fn args, _ -> {:apply, {:set_form, %{"system_prompt" => args["prompt"]}}} end
      ),
      Surface.tool(
        "set_identity",
        "Set the form's `key`, `name`, and `description`.",
        ["key", "name", "description"],
        :apply,
        fn args, _ -> {:apply, {:set_form, Map.take(args, ["key", "name", "description"])}} end
      ),
      Surface.tool(
        "set_model",
        "Set the form's `provider` and `model`.",
        ["provider", "model"],
        :apply,
        fn args, _ -> {:apply, {:set_form, Map.take(args, ["provider", "model"])}} end
      )
    ]
  end
end

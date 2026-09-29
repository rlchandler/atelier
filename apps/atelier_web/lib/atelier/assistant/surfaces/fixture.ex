defmodule Atelier.Assistant.Surfaces.Fixture do
  @moduledoc """
  The fixtures screens: the list, and the form for a new or an edited one.

  Apply edits land on the form's rows; creating a fixture outright writes it
  and the list refreshes.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Transcript
  alias Atelier.Web.Testing.Messages

  @impl true
  def name, do: "the fixtures screen"

  @impl true
  def context(assigns) do
    form = assigns[:fixture_form]

    Context.block("The agent", Context.definition(assigns[:definition])) <>
      Context.block(
        "Existing fixtures (name — first message)",
        Enum.map(assigns[:fixtures] || [], &summary/1)
      ) <>
      Context.block(
        "The fixture form as it stands",
        if(form,
          do:
            "name: #{form["name"]}\ndescription: #{form["description"]}\n\nmessages:\n" <>
              Context.messages(Messages.to_input(form["messages"] || [])) <>
              "\n\ncontext values: " <> Context.json(form["context"] || %{})
        )
      ) <>
      Context.block("Message shape for set_messages", message_shape())
  end

  defp summary(fixture) do
    first = fixture.input["messages"] |> List.wrap() |> List.first()

    "#{fixture.name} — #{if first, do: String.slice(Transcript.text_of(first["content"]), 0, 80), else: "(no messages)"}"
  end

  defp message_shape do
    """
    Each message is {"role": "user"|"assistant"|"system"|"tool", "content": "..."}.
    An assistant message may carry "tool_calls": [{"name": "...", "arguments": {...}}].
    A tool message carries "tool_results": [{"name": "...", "content": "...", "is_error": false}], answering the calls above it in order.
    """
  end

  @messages_schema %{
    "type" => "object",
    "properties" => %{"messages" => %{"type" => "array", "items" => %{"type" => "object"}}},
    "required" => ["messages"]
  }

  @impl true
  def tools(assigns) do
    editing? = assigns[:live_action] in [:new_fixture, :edit_fixture]

    form_tools = [
      Surface.tool(
        "set_messages",
        "Replace the form's conversation with `messages` (see the message shape).",
        @messages_schema,
        :apply,
        fn args, _ -> {:apply, {:set_messages, List.wrap(args["messages"])}} end
      ),
      Surface.tool(
        "set_context",
        "Set the form's context values: `values`, an object of variable name to value.",
        %{
          "type" => "object",
          "properties" => %{"values" => %{"type" => "object"}},
          "required" => ["values"]
        },
        :apply,
        fn args, _ -> {:apply, {:set_context, args["values"] || %{}}} end
      ),
      Surface.tool(
        "set_name",
        "Set the form's `name` and `description`.",
        ["name", "description"],
        :apply,
        fn args, _ -> {:apply, {:set_fixture_name, args}} end
      )
    ]

    list_tools = [
      Surface.tool(
        "create_fixture",
        "Create a fixture outright: `name`, `description`, and `messages` (see the message shape). Use this from the list; on the form, edit the form instead.",
        %{
          "type" => "object",
          "properties" => %{
            "name" => %{"type" => "string"},
            "description" => %{"type" => "string"},
            "messages" => %{"type" => "array", "items" => %{"type" => "object"}}
          },
          "required" => ["name", "messages"]
        },
        :write,
        fn args, env -> create(args, env) end
      ),
      Surface.tool(
        "read_fixture",
        "A fixture's messages and context, by `name`.",
        ["name"],
        :read,
        fn args, env -> read(args["name"], env) end
      )
    ]

    if editing?, do: form_tools ++ list_tools, else: list_tools
  end

  defp read(name, env) do
    case Enum.find(env.assigns[:fixtures] || [], &(&1.name == name)) do
      nil ->
        {:error, "no fixture named #{inspect(name)}"}

      fixture ->
        {:ok,
         Context.messages(fixture.input["messages"]) <>
           "\n\ncontext: " <> Context.json(fixture.input["context"] || %{})}
    end
  end

  defp create(args, env) do
    subject = env.assigns[:subject]
    rows = Messages.from_input(pair_results(List.wrap(args["messages"])))
    messages = Messages.to_input(rows)

    case Atelier.Fixtures.create(subject, %{
           "name" => args["name"],
           "description" => args["description"],
           "source" => "manual",
           "input" => %{"messages" => messages, "context" => %{}}
         }) do
      {:ok, fixture} ->
        {:ok, "created the fixture #{fixture.name} with #{length(messages)} messages",
         reload: true}

      {:error, changeset} ->
        {:error, Atelier.Errors.sentence(changeset)}
    end
  end

  @doc false
  # A result the model wrote names its tool but not the call; pair it with the
  # latest call of that name above it, so the rows read as a real exchange.
  def pair_results(messages) do
    {paired, _} =
      Enum.map_reduce(messages, [], fn message, calls ->
        message = Map.new(message, fn {k, v} -> {to_string(k), v} end)

        calls =
          case message["tool_calls"] do
            list when is_list(list) ->
              calls ++ Enum.map(list, &Map.new(&1, fn {k, v} -> {to_string(k), v} end))

            _ ->
              calls
          end

        {message, calls} =
          case message["tool_results"] do
            list when is_list(list) ->
              {results, calls} =
                Enum.map_reduce(list, calls, fn result, calls ->
                  result = Map.new(result, fn {k, v} -> {to_string(k), v} end)
                  {call, calls} = take_call(calls, result["name"])

                  {Map.put(
                     result,
                     "tool_call_id",
                     (call && call["call_id"]) || result["tool_call_id"]
                   ), calls}
                end)

              {Map.put(message, "tool_results", results), calls}

            _ ->
              {message, calls}
          end

        {message, calls}
      end)

    paired
  end

  defp take_call(calls, name) do
    case Enum.find_index(calls, &(&1["name"] == name)) do
      nil -> {nil, calls}
      i -> {Enum.at(calls, i), List.delete_at(calls, i)}
    end
  end
end

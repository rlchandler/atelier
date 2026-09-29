defmodule Atelier.Assistant.Surfaces.Draft do
  @moduledoc """
  The draft editor: the working copy, and the tools that change it.

  Every apply edit here lands on the working copy — the prompt, the model,
  the tools, the context variables — and the person saves the draft or
  discards it. Running a fixture runs the working copy as it stands.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "the draft editor"

  @impl true
  def context(assigns) do
    working = assigns[:working]
    live = assigns[:live]
    diff = assigns[:diff]

    Context.block("The agent", "#{assigns[:key]}#{agent_name(assigns)}") <>
      Context.block(
        "The working copy (what the person is editing; unsaved edits included)",
        Context.definition(working)
      ) <>
      Context.block("Changed from live", diff_summary(diff)) <>
      Context.block(
        "Fixtures this agent has (by name)",
        Enum.map(assigns[:fixtures] || [], & &1.name)
      ) <>
      Context.block("Test cases (by name)", Enum.map(assigns[:cases] || [], & &1.name)) <>
      Context.block("Tools in the catalog (name — description)", catalog(assigns)) <>
      Context.block("Live version", if(live, do: Context.definition(live)))
  end

  defp agent_name(%{agent: %{name: name}}) when is_binary(name), do: " (#{name})"
  defp agent_name(_), do: ""

  defp diff_summary(nil), do: "nothing"
  defp diff_summary(%{} = diff) when map_size(diff) == 0, do: "nothing"
  defp diff_summary(diff), do: Context.json(diff)

  defp catalog(assigns) do
    (assigns[:tool_catalog] || assigns[:catalog] || [])
    |> Enum.map(&"#{&1.name} — #{&1.description || ""}")
  end

  @impl true
  def tools(assigns) do
    [
      Surface.tool(
        "put_prompt",
        "Replace the system prompt on the working copy with `prompt`. Write the whole prompt, not a description of it.",
        ["prompt"],
        :apply,
        fn args, _env -> {:apply, {:put_prompt, args["prompt"]}} end
      ),
      Surface.tool(
        "put_model",
        "Set the model on the working copy: `provider` and `model`, optionally `temperature`.",
        %{
          "type" => "object",
          "properties" => %{
            "provider" => %{"type" => "string"},
            "model" => %{"type" => "string"},
            "temperature" => %{"type" => "number"}
          },
          "required" => ["provider", "model"]
        },
        :apply,
        fn args, _env -> {:apply, {:put_model, args}} end
      ),
      Surface.tool(
        "set_tools",
        "Set which catalog tools the agent may call: `names`, the complete list.",
        %{
          "type" => "object",
          "properties" => %{"names" => %{"type" => "array", "items" => %{"type" => "string"}}},
          "required" => ["names"]
        },
        :apply,
        fn args, _env -> {:apply, {:set_tools, List.wrap(args["names"])}} end
      ),
      Surface.tool(
        "declare_context_variable",
        "Declare a context variable the prompt references as {{name}}: `name`, `description`, and `required` (\"true\" or \"false\").",
        ["name", "description", "required"],
        :apply,
        fn args, _env -> {:apply, {:declare_context_variable, args}} end
      ),
      Surface.tool(
        "run_fixture",
        "Run the working copy against a fixture by `name` (one call, no tools executed) and return what the model answered.",
        ["name"],
        :read,
        fn args, env -> run_fixture(args["name"], env) end
      ),
      Surface.tool(
        "draft_change_request",
        "Fill in the change request's `title` for the person to open. Does not open it.",
        ["title"],
        :apply,
        fn args, _env -> {:apply, {:draft_change_request, args["title"]}} end
      )
    ] ++ maybe_read_fixture(assigns)
  end

  defp maybe_read_fixture(_assigns) do
    [
      Surface.tool(
        "read_fixture",
        "The messages and context of a fixture, by `name`.",
        ["name"],
        :read,
        fn args, env ->
          case find_fixture(env, args["name"]) do
            nil ->
              {:error, "no fixture named #{inspect(args["name"])}"}

            fixture ->
              {:ok,
               Context.messages(fixture.input["messages"]) <>
                 "\n\ncontext: " <> Context.json(fixture.input["context"] || %{})}
          end
        end
      )
    ]
  end

  defp find_fixture(env, name) do
    Enum.find(env.assigns[:fixtures] || [], &(&1.name == name))
  end

  # The working copy as of the turn, one replay call. The run is recorded like
  # any other, against the unsaved working copy, so it shows on the runs screen.
  defp run_fixture(name, env) do
    with %{} = fixture <- find_fixture(env, name) || {:error, "no fixture named #{inspect(name)}"},
         %{} = working <- env.assigns[:working] || {:error, "nothing to run"},
         %{} = agent <- env.assigns[:agent] || {:error, "no agent"} do
      case Atelier.Runs.run(Atelier.Subject.agent(agent), working, fixture,
             mode: :replay,
             target: {:working, Atelier.Definition.content_hash(working)},
             actor: env[:actor]
           ) do
        {:ok, %{status: "completed"} = run} ->
          {:ok, "run #{run.seq} answered:\n\n" <> Atelier.Schema.Run.response_text(run)}

        {:ok, run} ->
          {:error, "run #{run.seq} #{run.status}: #{run.error}"}

        {:error, reason} ->
          {:error, inspect(reason)}
      end
    end
  end
end

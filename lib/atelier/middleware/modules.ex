defmodule Atelier.Middleware.Modules do
  @moduledoc """
  The middleware registry: what the framework ships, plus what the host adds.

  The shipped `Atelier.Middleware.Registry`. Sagents' own middleware is
  registered under its last segment — `Summarization` rather than
  `Sagents.Middleware.Summarization` — because that is what a definition
  says and what a person reads. The library's capture middleware is here as
  `Observability`. A host adds its own:

      config :atelier,
        middleware: [
          OnboardingStructured: [
            module: MyApp.Middleware.OnboardingStructured,
            description: "Reads the model's structured output and records the field.",
            mutates_state: false,
            options: [
              %{"name" => "field", "type" => "string", "required" => true}
            ]
          ]
        ]

  A bare module is accepted where the description can wait: `Audit: MyApp.Audit`.
  A host entry under a shipped name wins, which is how one is replaced.

  `seed/0` writes a contract for every registered name that has none, so a
  fresh database has the catalog its registry implies. It never overwrites: a
  contract somebody edited in the builder is theirs.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Middleware.Registry

  @observability {"Observability", Atelier.Middleware.Observability,
                  "Records every model request, response and tool call as a trace. " <>
                    "Added to every agent the runtime builds, whether or not it is named here.",
                  false, []}

  # name, module, description, mutates_state, options
  @sagents [
    {"ConversationTitle", Sagents.Middleware.ConversationTitle,
     "Names the conversation from its first message. Spawns a second model call to do it, " <>
       "so it costs money beyond the turn itself.", true, []},
    {"Summarization", Sagents.Middleware.Summarization,
     "Rewrites the message history when it grows too long to send.", true, []},
    {"TodoList", Sagents.Middleware.TodoList,
     "Gives the agent a working task list, and a tool to manage it.", true, []},
    {"HumanInTheLoop", Sagents.Middleware.HumanInTheLoop,
     "Pauses before a named tool runs, so somebody can approve, edit or reject it.", false,
     [
       %{
         "name" => "interrupt_on",
         "type" => "map",
         "required" => true,
         "description" => "Which tools to pause on, and which decisions are allowed."
       }
     ]},
    {"SubAgent", Sagents.Middleware.SubAgent,
     "Gives the agent a `task` tool that runs another agent.", true, []},
    {"FileSystem", Sagents.Middleware.FileSystem,
     "A virtual filesystem, with tools to read and write it.", true, []},
    {"AskUserQuestion", Sagents.Middleware.AskUserQuestion,
     "Lets the agent ask the person a structured question mid-turn.", false, []},
    {"PatchToolCalls", Sagents.Middleware.PatchToolCalls,
     "Repairs malformed tool calls before they are executed.", false, []},
    {"DebugLog", Sagents.Middleware.DebugLog,
     "Logs each step of the agent loop, for development.", false, []}
  ]

  @impl Atelier.Middleware.Registry
  def implemented?(name), do: implementation(name) != nil

  @impl Atelier.Middleware.Registry
  def implementation(name) when is_binary(name) do
    case Map.get(entries(), name) do
      nil -> nil
      entry -> entry.module
    end
  end

  @impl Atelier.Middleware.Registry
  def implementations, do: entries() |> Map.keys() |> Enum.sort()

  @doc "Every registered middleware, by name: module, description, options, mutates_state."
  @spec entries() :: %{String.t() => map()}
  def entries do
    shipped =
      for {name, module, description, mutates, options} <- [@observability | @sagents],
          Code.ensure_loaded?(module),
          into: %{},
          do:
            {name,
             %{module: module, description: description, mutates_state: mutates, options: options}}

    Map.merge(shipped, host_entries())
  end

  @doc """
  Write a contract for every registered middleware that has none.

  Idempotent, never overwriting. Returns what happened to each name.
  """
  @spec seed() :: [{String.t(), :seeded | :present | {:error, term()}}]
  def seed do
    for {name, entry} <- entries() |> Enum.sort_by(&elem(&1, 0)) do
      case Atelier.middleware_contract(name) do
        nil -> {name, insert(name, entry)}
        _existing -> {name, :present}
      end
    end
  end

  defp insert(name, entry) do
    attrs = %{
      name: name,
      description: entry.description,
      options: entry.options,
      mutates_state: entry.mutates_state,
      changelog: "Seeded from the registry"
    }

    case Atelier.upsert_middleware(attrs) do
      {:ok, _contract} -> :seeded
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp host_entries do
    :atelier
    |> Application.get_env(:middleware, [])
    |> Enum.map(fn {name, spec} -> {to_string(name), normalise(spec)} end)
    |> Map.new()
  end

  defp normalise(module) when is_atom(module),
    do: %{module: module, description: nil, mutates_state: false, options: []}

  defp normalise(spec) when is_list(spec) or is_map(spec) do
    spec = Map.new(spec)

    %{
      module: Map.fetch!(spec, :module),
      description: Map.get(spec, :description),
      mutates_state: Map.get(spec, :mutates_state, false),
      options: Map.get(spec, :options, [])
    }
  end
end

defmodule Atelier.Assistant.Surfaces.Runs do
  @moduledoc """
  The runs screen: read the runs, explain a difference, and bridge — a
  prompt fix onto the draft, a good run into a case.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Schema.Run
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunsView

  @impl true
  def name, do: "the runs screen"

  @impl true
  def context(assigns) do
    runs = assigns[:runs] || []
    comparison = RunsView.compare(runs, assigns[:compare_ids] || [])
    transcript = assigns[:transcript]

    Context.block("The agent", Context.definition(assigns[:definition])) <>
      Context.block(
        "Runs on screen (#seq · label · against · status · response, first 300 chars)",
        Enum.map(runs, &line/1)
      ) <>
      Context.block(
        "Comparison the person selected",
        comparison && Context.json(Map.drop(comparison, ["response"]))
      ) <>
      Context.block("Open transcript", transcript && transcript(transcript))
  end

  defp line(%Run{} = run) do
    "#{run.seq} · #{run.label} · #{RunsView.target_label(run)} · #{run.status} · " <>
      String.slice(run.error || Run.response_text(run), 0, 300)
  end

  defp transcript(%Run{} = run) do
    "run #{run.seq}\nrequest system prompt:\n#{Context.fence(run.request["system"])}\n\nmessages:\n" <>
      Context.messages(run.request["messages"]) <>
      "\n\nresponse:\n" <>
      Context.fence(Run.response_text(run)) <>
      if(run.error, do: "\n\nerror: #{run.error}", else: "")
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "read_run",
        "A run's full request and response, by `seq`.",
        ["seq"],
        :read,
        fn args, env -> read(args["seq"], env) end
      ),
      Surface.tool(
        "propose_prompt_fix",
        "Put `prompt` on the agent's draft (opening one if needed) and take the person to the editor. Say what you changed and why first.",
        ["prompt"],
        :write,
        fn args, env -> propose(args["prompt"], env) end
      ),
      Surface.tool(
        "promote_to_case",
        "Make a test case from a run by `seq`: `name` and `assertions` (textual: contains / not_contains / equals / matches with config text or pattern).",
        %{
          "type" => "object",
          "properties" => %{
            "seq" => %{"type" => "string"},
            "name" => %{"type" => "string"},
            "assertions" => %{"type" => "array", "items" => %{"type" => "object"}}
          },
          "required" => ["seq", "name", "assertions"]
        },
        :write,
        fn args, env -> promote(args, env) end
      ),
      Surface.tool(
        "rate_run",
        "Rate a run by `seq` (`rating` 1–5) and leave `notes`.",
        ["seq", "rating", "notes"],
        :write,
        fn args, env -> rate(args, env) end
      )
    ]
  end

  defp find(env, seq) do
    Enum.find(env.assigns[:runs] || [], &(to_string(&1.seq) == to_string(seq)))
  end

  defp read(seq, env) do
    case find(env, seq) do
      nil -> {:error, "no run ##{seq} on screen"}
      run -> {:ok, transcript(run)}
    end
  end

  defp propose(prompt, env) when is_binary(prompt) do
    agent = env.assigns[:owner]
    actor = env[:actor]

    with %{} <- agent || {:error, "no agent"},
         {:ok, draft} <- Atelier.Drafts.open(agent, actor),
         {:ok, current} <-
           Atelier.Drafts.definition(Atelier.Definitions.get_agent_by_key(agent.key)),
         {:ok, _} <- Atelier.Drafts.update(draft, %{current | system_prompt: prompt}, actor) do
      {:ok, "the prompt is on the draft; opening the editor",
       navigate: Paths.draft(env.assigns[:prefix], agent.key)}
    else
      {:error, {:held_by, who}} -> {:error, "the draft is held by #{who}"}
      {:error, :forbidden} -> {:error, "putting a prompt on the draft needs the draft permission"}
      {:error, why} -> {:error, inspect(why)}
    end
  end

  defp promote(args, env) do
    with %Run{} = run <- find(env, args["seq"]) || {:error, "no run ##{args["seq"]} on screen"},
         {:ok, assertions} <-
           Atelier.Assistant.Surfaces.Case.validate(List.wrap(args["assertions"])),
         {:ok, test_case} <-
           Atelier.Tests.promote_run(run, %{"name" => args["name"], "assertions" => assertions}) do
      {:ok, "made the case #{test_case.name} from run #{run.seq}", reload: true}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Atelier.Web.Testing.FixtureForm.errors(changeset)}

      {:error, why} ->
        {:error, why}
    end
  end

  defp rate(args, env) do
    with %Run{} = run <- find(env, args["seq"]) || {:error, "no run ##{args["seq"]} on screen"},
         {:ok, _} <-
           Atelier.Runs.review(run, %{rating: parse_int(args["rating"]), notes: args["notes"]}) do
      {:ok, "rated run #{run.seq}", reload: true}
    else
      {:error, %Ecto.Changeset{}} -> {:error, "a rating is 1 to 5"}
      {:error, why} -> {:error, why}
    end
  end

  defp parse_int(value) when is_integer(value), do: value

  defp parse_int(value) when is_binary(value),
    do: with({n, _} <- Integer.parse(value), do: n, else: (_ -> nil))

  defp parse_int(_), do: nil
end

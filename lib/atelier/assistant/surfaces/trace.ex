defmodule Atelier.Assistant.Surfaces.Trace do
  @moduledoc """
  One trace: explain what happened, and keep the turn worth keeping.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.Messages

  @impl true
  def name, do: "a trace"

  @impl true
  def context(assigns) do
    trace = assigns[:trace]
    events = if trace, do: Atelier.Traces.events(trace.id), else: []

    Context.block(
      "The trace",
      trace &&
        "kind #{trace.kind} · #{trace.status} · #{trace.provider}/#{trace.model} · #{trace.event_count} events#{if trace.error, do: " · error: #{trace.error}"}"
    ) <>
      Context.block("Events (seq · type · summary)", Enum.map(events, &line/1))
  end

  defp line(event) do
    "#{event.seq} · #{event.type} · #{summary(event)}"
  end

  defp summary(%{type: "llm_interaction", payload: payload}) do
    "response: " <>
      String.slice(Messages.text_of(get_in(payload, ["response", "content"])), 0, 300)
  end

  defp summary(%{type: "tool_call", payload: payload}),
    do: "#{payload["name"]}(#{Context.json(payload["arguments"] || %{})})"

  defp summary(%{type: "tool_result", payload: payload}),
    do: "#{payload["name"]} → #{String.slice(Messages.text_of(payload["result"]), 0, 200)}"

  defp summary(%{type: "error", payload: payload}), do: payload["message"] || ""
  defp summary(%{payload: payload}), do: String.slice(Context.json(payload), 0, 200)

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "read_turn",
        "An llm_interaction event in full, by `seq`: the request and the response.",
        ["seq"],
        :read,
        fn args, env -> read(args["seq"], env) end
      ),
      Surface.tool(
        "make_fixture",
        "Keep the turn at `seq` as a fixture on the agent, with what production answered as its baseline run, and take the person to the draft editor on it.",
        ["seq"],
        :write,
        fn args, env -> make_fixture(args["seq"], env) end
      )
    ]
  end

  defp event(env, seq) do
    trace = env.assigns[:trace]
    trace && Enum.find(Atelier.Traces.events(trace.id), &(to_string(&1.seq) == to_string(seq)))
  end

  defp read(seq, env) do
    case event(env, seq) do
      %{type: "llm_interaction", payload: payload} ->
        request = payload["request"] || %{}

        {:ok,
         "system prompt:\n#{Context.fence(request["system"])}\n\nmessages:\n#{Context.messages(request["messages"])}\n\nresponse:\n#{Context.fence(Messages.text_of(get_in(payload, ["response", "content"])))}"}

      %{payload: payload} ->
        {:ok, Context.json(payload)}

      nil ->
        {:error, "no event ##{seq}"}
    end
  end

  defp make_fixture(seq, env) do
    trace = env.assigns[:trace]
    agent = env.assigns[:agent]

    with %{} <- agent || {:error, "this trace is not from an agent the builder has adopted"},
         %{type: "llm_interaction"} = event <- event(env, seq) || {:error, "no event ##{seq}"},
         {:ok, fixture} <- Atelier.Fixtures.from_trace(trace, event) do
      {:ok, "kept turn #{seq} as the fixture #{fixture.name}; opening the editor on it",
       navigate: Paths.draft_with_fixture(env.assigns[:prefix], agent.key, fixture.id)}
    else
      %{} -> {:error, "event ##{seq} is not a model turn"}
      {:error, why} -> {:error, inspect(why)}
    end
  end
end

defmodule Atelier.Assistant do
  @moduledoc """
  A chat on every screen, with an agent behind it that reads the page and
  edits it on the person's behalf.

  A **session** is a surface (`Atelier.Assistant.Surface`), an actor, and a
  transcript, held by the panel that opened it. A **turn** is one message
  from the person: under `Atelier.Assistant.Tasks`, the assistant's
  definition is run through the configured runtime with the transcript as
  input, the surface's tools bound, and streaming callbacks that broadcast
  what happens on the session's topic. The runtime is the host's, so the
  spend is gated the way every builder run's is; with capture on, the turn
  is a trace under `atelier:assistant`.

  Nothing persists between page loads. The transcript is the panel's, and a
  conversation worth keeping is a fixture.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Actor
  alias Atelier.Assistant.Baseline
  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Tools
  alias Atelier.Config

  defstruct id: nil, surface: nil, actor: nil, transcript: [], usage: %{}, busy?: false

  @type t :: %__MODULE__{}

  @max_turns 12

  ## Sessions -----------------------------------------------------------------

  @doc "A session on `surface`, for `actor`."
  @spec new(module(), Actor.t() | nil) :: t()
  def new(surface, actor) do
    %__MODULE__{
      id: Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false),
      surface: surface,
      actor: actor || Actor.anonymous()
    }
  end

  @doc "The PubSub topic a session's events arrive on."
  @spec topic(String.t()) :: String.t()
  def topic(id), do: "atelier:assistant:#{id}"

  @doc "Subscribe the caller to a session's events."
  @spec subscribe(t()) :: :ok | {:error, term()}
  def subscribe(%__MODULE__{id: id}), do: Phoenix.PubSub.subscribe(Config.pubsub!(), topic(id))

  @doc "Unsubscribe."
  @spec unsubscribe(t()) :: :ok
  def unsubscribe(%__MODULE__{id: id}),
    do: Phoenix.PubSub.unsubscribe(Config.pubsub!(), topic(id))

  @doc "The transcript with the assistant's reply appended — the panel does this on `:message`."
  @spec reply(t(), String.t(), map()) :: t()
  def reply(%__MODULE__{} = session, text, usage) do
    %{
      session
      | transcript: session.transcript ++ [%{"role" => "assistant", "content" => text}],
        usage: add_usage(session.usage, usage),
        busy?: false
    }
  end

  @doc "A session that is no longer waiting on a turn."
  @spec settle(t()) :: t()
  def settle(%__MODULE__{} = session), do: %{session | busy?: false}

  defp add_usage(total, usage) when is_map(usage) do
    Map.merge(total, usage, fn _k, a, b -> (a || 0) + (b || 0) end)
  end

  defp add_usage(total, _), do: total

  ## Turns --------------------------------------------------------------------

  @doc """
  One message from the person. Returns the session with the message on the
  transcript and `busy?` set; the reply and everything on the way to it
  arrive on the session's topic as `{:atelier_assistant, id, event}`:

    * `{:delta, text}` — a streamed piece of the reply
    * `{:tool, text}` — a tool was called
    * `{:navigate, path}` — a write made somewhere else the place to be
    * `{:message, text, usage}` — the reply, whole
    * `{:done}` — the turn ended
    * `{:error, text}` — the turn failed, in words

  `env` is what the surface's tools need: `assigns` (the LiveView's, now)
  and `live` (its pid, for apply edits).
  """
  @spec turn(t(), String.t(), map()) :: t()
  def turn(%__MODULE__{} = session, text, env) when is_binary(text) do
    session = %{
      session
      | transcript: session.transcript ++ [%{"role" => "user", "content" => text}],
        busy?: true
    }

    env = Map.merge(env, %{actor: session.actor, notify: &broadcast(session.id, &1)})

    {:ok, _pid} =
      Task.Supervisor.start_child(Atelier.Assistant.Tasks, fn -> run_turn(session, env) end)

    session
  end

  @doc false
  def run_turn(%__MODULE__{} = session, env) do
    definition = definition()
    surface = session.surface
    assigns = Map.get(env, :assigns, %{})

    context =
      "\n\n# The page\n\nThe person is on #{surface.name()}.\n\n" <>
        Context.fit(surface.context(assigns))

    tools = Tools.build(surface.tools(assigns), env)
    agent_id = "atelier-assistant-#{session.id}"

    result =
      cond do
        Config.runtime() == nil ->
          {:error, "no runtime is configured, so the assistant cannot run here"}

        not Config.spend?() ->
          {:error, :spend_disabled}

        true ->
          runtime = Config.runtime()

          runtime.run(definition, %{"messages" => session.transcript},
            mode: :integration,
            tools: tools,
            system_prompt: definition.system_prompt <> context,
            callbacks: [callbacks(session.id)],
            agent_id: agent_id,
            kind: "atelier:assistant",
            max_turns: @max_turns,
            actor: session.actor,
            extra_middleware:
              Atelier.Observability.middleware(
                agent_id: agent_id,
                agent_key: Baseline.key(),
                kind: "atelier:assistant"
              )
          )
      end

    case result do
      {:ok, execution} ->
        text =
          Atelier.Web.Testing.Messages.text_of(get_in(execution, [:final_message, "content"]))

        broadcast(session.id, {:message, text, execution[:token_usage] || %{}})
        broadcast(session.id, {:done})

      {:interrupt, execution, _} ->
        text =
          Atelier.Web.Testing.Messages.text_of(get_in(execution, [:final_message, "content"]))

        broadcast(session.id, {:message, text, execution[:token_usage] || %{}})
        broadcast(session.id, {:done})

      {:error, reason} ->
        broadcast(session.id, {:error, explain(reason)})
    end
  rescue
    error -> broadcast(session.id, {:error, Exception.message(error)})
  end

  @doc "The assistant's definition: the adopted one when there is one, else the baseline."
  @spec definition() :: Atelier.Definition.t()
  def definition do
    Atelier.Resolver.resolve(Baseline.key(), fallback: &Baseline.definition/0)
  rescue
    _ -> Baseline.definition()
  end

  defp callbacks(id) do
    %{
      on_llm_new_delta: fn _chain, deltas ->
        text = deltas |> List.wrap() |> Enum.map_join("", &delta_text/1)
        if text != "", do: broadcast(id, {:delta, text})
      end,
      on_tool_execution_completed: fn _chain, call, _result ->
        broadcast(id, {:tool, Map.get(call, :name) || "tool"})
      end
    }
  end

  defp delta_text(%{content: content}) when is_binary(content), do: content

  defp delta_text(%{content: parts}) when is_list(parts),
    do: Atelier.Web.Testing.Messages.text_of(parts)

  defp delta_text(_), do: ""

  defp broadcast(id, event) do
    Phoenix.PubSub.broadcast(Config.pubsub!(), topic(id), {:atelier_assistant, id, event})
  end

  defp explain(:spend_disabled),
    do: "This node may not spend on the assistant: the host's spend switch is off."

  defp explain(reason) when is_binary(reason), do: reason
  defp explain(reason), do: inspect(reason)
end

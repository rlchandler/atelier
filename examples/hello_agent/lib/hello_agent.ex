defmodule HelloAgent do
  @moduledoc """
  The smallest host Atelier has: one agent, one tool, no web layer.

  The agent is called `hello`. Its prompt, model and tool list live in the
  database — a migration put them there — and `Atelier.build_agent/2` turns
  them into a `Sagents.Agent` with the prompt's `{{name}}` filled in and the
  `clock` tool bound to `HelloAgent.Tools.Clock`. Running it is the
  framework's job, and it is done here, in the host, where it belongs.

      iex> HelloAgent.greet("Ada")
      "Hello Ada! It is 2026-09-14T21:30:00Z ..."
  """

  alias LangChain.Message
  alias Sagents.Agent
  alias Sagents.Middleware
  alias Sagents.State

  @agent_key "hello"

  @doc "The key the agent is adopted under."
  def agent_key, do: @agent_key

  @doc """
  Build the `hello` agent for a conversation.

  `name` fills the prompt's declared `{{name}}` variable. `conversation_id` is
  the identity the agent runs under; anything the tools should know goes in
  `:tool_context`.
  """
  @spec build(String.t(), String.t()) :: {:ok, Agent.t()} | {:error, term()}
  def build(name, conversation_id \\ "hello-#{System.unique_integer([:positive])}") do
    Atelier.build_agent(@agent_key,
      agent_id: conversation_id,
      context: %{"name" => name},
      tool_context: %{conversation_id: conversation_id},
      # What the trace is filed under. The host's word, not the library's.
      kind: "greeting",
      # The framework fits every agent with a default kit — a todo list, a
      # virtual filesystem, a subagent runner. A greeter needs none of it.
      replace_default_middleware: true
    )
  end

  @doc """
  Greet `name`, and return what the agent said.

  `conversation_id` is the identity the run happens under, and so the id its
  trace carries — a caller that wants to find the trace afterwards picks one
  and passes it.
  """
  @spec greet(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def greet(name, conversation_id \\ "hello-#{System.unique_integer([:positive])}") do
    with {:ok, agent} <- build(name, conversation_id),
         state = State.new!(%{messages: [Message.new_user!("Hi!")]}),
         {:ok, final} <- execute(agent, state) do
      {:ok, final |> last_assistant_text()}
    end
  end

  # `collect_callbacks/1` is what lets the middleware — including the trace
  # capture the library adds — see each model call. Easy to forget, and the
  # symptom is a trace with nothing in it.
  defp execute(agent, state) do
    case Agent.execute(agent, state, callbacks: Middleware.collect_callbacks(agent.middleware)) do
      {:ok, final} -> {:ok, final}
      {:ok, final, _extra} -> {:ok, final}
      {:interrupt, _state, data} -> {:error, {:interrupted, data}}
      {:pause, _state} -> {:error, :paused}
      {:error, reason} -> {:error, reason}
    end
  end

  defp last_assistant_text(%State{messages: messages}) do
    messages
    |> Enum.filter(&(&1.role == :assistant))
    |> List.last()
    |> case do
      nil -> ""
      message -> text(message.content)
    end
  end

  # Text parts only. A model that thinks out loud answers with a thinking part
  # before its text, and that is not what was said to the person.
  defp text(content) when is_binary(content), do: content
  defp text(parts) when is_list(parts), do: parts |> Enum.map(&text/1) |> Enum.join()
  defp text(%{type: :text, content: content}) when is_binary(content), do: content
  defp text(_other), do: ""
end

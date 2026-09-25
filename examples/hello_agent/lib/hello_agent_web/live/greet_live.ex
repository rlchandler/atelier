defmodule HelloAgentWeb.GreetLive do
  @moduledoc """
  Talk to the agent from the browser.

  Type a name, and the `hello` agent — built by `HelloAgent.build/2` from the
  live definition, run through the framework — greets it. The run happens in a
  task so the page stays responsive, and when it finishes the reply appears
  with a link to the trace the run left, which is where the builder shows
  what the model was sent and what it did.
  """

  use Phoenix.LiveView

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "hello_agent",
       name: "",
       reply: nil,
       error: nil,
       trace_id: nil,
       busy: false
     )}
  end

  @impl true
  def handle_event("greet", %{"name" => name}, socket) do
    name = String.trim(name)

    if name == "" or socket.assigns.busy do
      {:noreply, socket}
    else
      conversation_id = "greet-#{System.unique_integer([:positive])}"

      {:noreply,
       socket
       |> assign(name: name, busy: true, reply: nil, error: nil, trace_id: nil)
       |> start_async(:greet, fn -> {greeter().greet(name, conversation_id), conversation_id} end)}
    end
  end

  @impl true
  def handle_async(:greet, {:ok, {result, conversation_id}}, socket) do
    socket = assign(socket, busy: false, trace_id: trace_id(conversation_id))

    case result do
      {:ok, reply} -> {:noreply, assign(socket, reply: reply)}
      {:error, reason} -> {:noreply, assign(socket, error: inspect(reason))}
    end
  end

  def handle_async(:greet, {:exit, reason}, socket) do
    {:noreply, assign(socket, busy: false, error: "the run crashed: #{inspect(reason)}")}
  end

  # The trace this conversation's run left, if capture is on. Traces are the
  # library's; the id the agent ran under is how a host finds its own.
  defp trace_id(conversation_id) do
    Atelier.flush_traces()

    case Enum.find(Atelier.traces(kind: "greeting", limit: 20), &(&1.agent_id == conversation_id)) do
      nil -> nil
      trace -> trace.id
    end
  end

  # Swapped in tests, where a real provider is neither available nor wanted.
  defp greeter, do: Application.get_env(:hello_agent, :greeter, HelloAgent)

  @impl true
  def render(assigns) do
    ~H"""
    <main>
      <nav class="meta">
        <b>Greeting</b> · <a href="/story">Story</a> · <a href="/story-driver">Story, driven</a> · <a href="/atelier">Builder</a>
      </nav>
      <h1>hello_agent</h1>
      <p class="meta">
        The <code>hello</code> agent, built from its live definition and run for real.
        Edit it in <a href="/atelier/hello">the builder</a>.
      </p>

      <form phx-submit="greet">
        <input type="text" name="name" value={@name} placeholder="Your name" autocomplete="off" />
        <button type="submit" disabled={@busy}>{if @busy, do: "Greeting…", else: "Greet me"}</button>
      </form>

      <div :if={@reply} class="reply text">{@reply}</div>
      <div :if={@error} class="reply error">{@error}</div>

      <p :if={@trace_id} class="meta">
        <a href={"/atelier/traces/#{@trace_id}"}>What the model was sent, and what it did</a>
      </p>
    </main>
    """
  end
end

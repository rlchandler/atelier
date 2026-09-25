defmodule HelloAgentWeb.StoryLive do
  @moduledoc """
  Run the `story` chain from the browser.

  A topic goes in; the outline step runs and the chain parks at its gate. An
  approval lets the writing step run. Each step's answer appears as it lands,
  and the finished run links to the chain's trace page in the builder, which
  shows every step with what it was handed and what it answered.

  Deliberately a separate page from `/greet`: that one runs a single agent
  through the framework directly, and this one runs a chain through the
  library's runner. They are two different things a host does.
  """

  use Phoenix.LiveView

  alias HelloAgent.Story

  @impl true
  def mount(_params, session, socket) do
    {:ok,
     assign(socket,
       page_title: "story",
       actor: actor(session),
       topic: "",
       run: nil,
       steps: [],
       state: :idle,
       error: nil
     )}
  end

  @impl true
  def handle_event("start", %{"topic" => topic}, socket) do
    topic = String.trim(topic)

    if topic == "" or socket.assigns.state in [:outlining, :writing] do
      {:noreply, socket}
    else
      actor = socket.assigns.actor

      {:noreply,
       socket
       |> assign(topic: topic, run: nil, steps: [], error: nil, state: :outlining)
       |> start_async(:advance, fn ->
         with {:ok, run} <- Story.start(topic, actor), do: Story.advance(run)
       end)}
    end
  end

  def handle_event("approve", _params, %{assigns: %{run: run, actor: actor}} = socket)
      when not is_nil(run) do
    {:noreply,
     socket
     |> assign(state: :writing, error: nil)
     |> start_async(:advance, fn ->
       with {:ok, run} <- Story.approve(run, actor), do: Story.advance(run)
     end)}
  end

  @impl true
  def handle_async(:advance, {:ok, outcome}, socket) do
    socket =
      case outcome do
        {:gated, run, _step} -> assign(socket, run: run, steps: Story.steps(run), state: :gated)
        {:done, run} -> assign(socket, run: run, steps: Story.steps(run), state: :done)
        {:failed, run, step, reason} -> failed(socket, run, "#{step["name"]}: #{reason}")
        {:error, reason} -> failed(socket, socket.assigns.run, inspect(reason))
      end

    {:noreply, socket}
  end

  def handle_async(:advance, {:exit, reason}, socket),
    do: {:noreply, failed(socket, socket.assigns.run, "the run crashed: #{inspect(reason)}")}

  defp failed(socket, run, message) do
    steps = if run, do: Story.steps(run), else: socket.assigns.steps
    assign(socket, run: run, steps: steps, state: :failed, error: message)
  end

  # Who approves. A real host would build this from the signed-in user; here
  # everyone is the one developer, the same as the builder's actor plug says.
  defp actor(_session),
    do: Atelier.Actor.new("developer", permissions: Atelier.Actor.permissions())

  @impl true
  def render(assigns) do
    ~H"""
    <main>
      <nav class="meta">
        <a href="/greet">Greeting</a> · <b>Story</b> · <a href="/story-driver">Story, driven</a> · <a href="/atelier">Builder</a>
      </nav>
      <h1>story</h1>
      <p class="meta">
        A two-step chain: <code>Outline</code>, then — once you approve the outline —
        <code>Write</code>. Edit the steps in <a href="/atelier/chains/story">the builder</a>.
      </p>

      <form phx-submit="start">
        <input type="text" name="topic" value={@topic} placeholder="A topic" autocomplete="off" />
        <button type="submit" disabled={@state in [:outlining, :writing]}>
          {if @state == :outlining, do: "Outlining…", else: "Write a story"}
        </button>
      </form>

      <section :for={step <- @steps} class="reply">
        <div class="meta">{step.name}</div>
        <div class="text">{step.output}</div>
      </section>

      <div :if={@state == :gated} class="reply gate">
        <p class="meta">The chain is parked at the <code>Write</code> step, which needs an approval.</p>
        <button phx-click="approve">Approve the outline and write it</button>
      </div>

      <p :if={@state == :writing} class="meta">Writing…</p>
      <div :if={@error} class="reply error">{@error}</div>

      <p :if={@run && @state in [:done, :failed]} class="meta">
        <a href={"/atelier/chains/story/traces/#{@run.id}"}>Every step, with what it was handed and what it answered</a>
      </p>
    </main>
    """
  end
end

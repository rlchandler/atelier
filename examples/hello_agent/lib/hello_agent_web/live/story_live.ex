defmodule HelloAgentWeb.StoryLive do
  @moduledoc """
  Run the `story` composition from the browser.

  A topic goes in; the outline node runs and the run parks at its gate. An
  approval lets the writing node run. Each node's answer appears as it lands,
  and the finished run links to the builder's traces, which show every node
  with what it was handed and what it answered.

  Deliberately a separate page from `/greet`: that one runs a single agent
  through the framework directly, and this one runs a composition through the
  library's engine. They are two different things a host does.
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
       nodes: [],
       gated_node: nil,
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
       |> assign(topic: topic, run: nil, nodes: [], error: nil, state: :outlining)
       |> start_async(:advance, fn ->
         with {:ok, run} <- Story.start(topic, actor), do: Story.advance(run)
       end)}
    end
  end

  def handle_event("approve", _params, %{assigns: %{run: run, actor: actor}} = socket)
      when not is_nil(run) do
    node = socket.assigns.gated_node

    {:noreply,
     socket
     |> assign(state: :writing, error: nil)
     |> start_async(:advance, fn ->
       # The approval names the node it is for: a gate holds its own node, and
       # approving one never opens another.
       with {:ok, run} <- Story.approve(run, node, actor), do: Story.advance(run)
     end)}
  end

  @impl true
  def handle_async(:advance, {:ok, outcome}, socket) do
    socket =
      case outcome do
        {:gated, run, node} ->
          assign(socket, run: run, nodes: Story.nodes(run), gated_node: node, state: :gated)

        {:done, run} ->
          assign(socket, run: run, nodes: Story.nodes(run), state: :done)

        {:failed, run, node, reason} ->
          failed(socket, run, "#{node["label"]}: #{inspect(reason)}")

        {:error, reason} ->
          failed(socket, socket.assigns.run, inspect(reason))
      end

    {:noreply, socket}
  end

  def handle_async(:advance, {:exit, reason}, socket),
    do: {:noreply, failed(socket, socket.assigns.run, "the run crashed: #{inspect(reason)}")}

  defp failed(socket, run, message) do
    nodes = if run, do: Story.nodes(run), else: socket.assigns.nodes
    assign(socket, run: run, nodes: nodes, state: :failed, error: message)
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
        A two-node composition: <code>Outline</code>, then — once you approve the outline —
        <code>Write</code>. Its runs and traces are in <a href="/atelier/traces">the builder</a>.
      </p>

      <form phx-submit="start">
        <input type="text" name="topic" value={@topic} placeholder="A topic" autocomplete="off" />
        <button type="submit" disabled={@state in [:outlining, :writing]}>
          {if @state == :outlining, do: "Outlining…", else: "Write a story"}
        </button>
      </form>

      <section :for={node <- @nodes} class="reply">
        <div class="meta">{node.name}</div>
        <div class="text">{node.output}</div>
      </section>

      <div :if={@state == :gated} class="reply gate">
        <p class="meta">The run is parked at the <code>Write</code> node, which needs an approval.</p>
        <button phx-click="approve">Approve the outline and write it</button>
      </div>

      <p :if={@state == :writing} class="meta">Writing…</p>
      <div :if={@error} class="reply error">{@error}</div>

      <p :if={@run && @state in [:done, :failed]} class="meta">
        <a href="/atelier/traces">Every node, with what it was handed and what it answered</a>
      </p>
    </main>
    """
  end
end

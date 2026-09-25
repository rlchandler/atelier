defmodule HelloAgentWeb.StoryDriverLive do
  @moduledoc """
  The same page as `/story`, driven through `Atelier.Chains.Driver`.

  Side by side with `HelloAgentWeb.StoryLive` on purpose. That page calls the
  library's advance-and-approve functions itself and pattern-matches each
  outcome; this one calls `HelloAgent.StoryDriver.drive/1` and reads where
  the chain got to off the request afterwards. Same chain, same agents, same
  gate — the difference is who owns the loop.
  """

  use Phoenix.LiveView

  alias HelloAgent.{Stories, Story, StoryDriver}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "story, driven",
       actor: Atelier.Actor.new("developer", permissions: Atelier.Actor.permissions()),
       topic: "",
       request: nil,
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
      request = Stories.create(topic)

      {:noreply,
       socket
       |> assign(topic: topic, request: request, steps: [], error: nil, state: :outlining)
       |> drive(request)}
    end
  end

  def handle_event("approve", _params, %{assigns: %{request: request, actor: actor}} = socket)
      when not is_nil(request) do
    request = Stories.approve(request.id, actor)
    {:noreply, socket |> assign(request: request, state: :writing, error: nil) |> drive(request)}
  end

  # One call, whatever state the request is in. The driver opens the run or
  # resumes it, and stops at the gate or the end.
  defp drive(socket, request),
    do: start_async(socket, :drive, fn -> StoryDriver.drive(request) end)

  @impl true
  def handle_async(:drive, {:ok, outcome}, socket) do
    request = Stories.get(socket.assigns.request.id)
    steps = if request.run_id, do: Story.steps(Atelier.run(request.run_id)), else: []

    state =
      case outcome do
        {:ok, :gated} -> :gated
        {:ok, :done} -> :done
        {:error, _reason} -> :failed
      end

    {:noreply, assign(socket, request: request, steps: steps, state: state, error: request.error)}
  end

  def handle_async(:drive, {:exit, reason}, socket),
    do: {:noreply, assign(socket, state: :failed, error: "the run crashed: #{inspect(reason)}")}

  @impl true
  def render(assigns) do
    ~H"""
    <main>
      <nav class="meta">
        <a href="/greet">Greeting</a> · <a href="/story">Story</a> · <b>Story, driven</b> · <a href="/atelier">Builder</a>
      </nav>
      <h1>story, driven</h1>
      <p class="meta">
        The same two-step chain as <a href="/story">/story</a>, run through
        <code>Atelier.Chains.Driver</code>: the loop is the library's, and the host answers
        only whether the outline was approved.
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
        <p class="meta">
          The driver parked the chain at the <code>Write</code> step and marked the request
          <code>awaiting_approval</code>.
        </p>
        <button phx-click="approve">Approve the outline and write it</button>
      </div>

      <p :if={@state == :writing} class="meta">Writing…</p>
      <div :if={@error} class="reply error">{@error}</div>

      <p :if={@request && @request.run_id && @state in [:done, :failed]} class="meta">
        <a href={"/atelier/chains/story/traces/#{@request.run_id}"}>Every step, with what it was handed and what it answered</a>
      </p>
    </main>
    """
  end
end

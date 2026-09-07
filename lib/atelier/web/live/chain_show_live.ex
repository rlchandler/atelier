defmodule Atelier.Web.ChainShowLive do
  @moduledoc """
  A chain end to end: which agents, in what order, at which versions.

  The version column is the part worth looking at. Each step is pinned, so this
  page answers "what is actually running" rather than "what would run if every
  step were current" — and it shows when a step's agent has moved on since the
  chain was published, which is the state most likely to surprise someone.

  Reordering produces a new chain version. Step 3 reading step 2's output is the
  entire structure of a chain, so moving one is a change, not a preference.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Chains
  alias Atelier.Definitions
  alias Atelier.Fixtures
  alias Atelier.Subject
  alias Atelier.Tests
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.RunModal
  alias Atelier.Web.Testing.Targets

  @impl true
  def mount(%{"chain_key" => key}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 2)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       key: key,
       page_title: key,
       flash_note: nil,
       actor: Atelier.Web.Router.actor_from_session(session),
       rt: nil
     )
     |> load()}
  end

  defp load(socket) do
    key = socket.assigns.key
    chain = Chains.get(key)
    version = chain && Chains.active_version(key)

    subject = chain && Subject.chain(chain)

    assign(socket,
      chain: chain,
      subject: subject,
      version: version,
      versions: (chain && Chains.versions(chain)) || [],
      steps: annotate(version),
      cases: (subject && Tests.list(subject)) || [],
      fixtures: (subject && Fixtures.list(subject)) || [],
      last_test_run: (subject && subject |> Tests.list_runs(limit: 1) |> List.first()) || nil
    )
  end

  # Each step, plus whether its agent has moved on since the chain pinned it.
  # A pin that has fallen behind is not an error — it is the normal state after
  # someone publishes a step — but it is the thing you came here to find out.
  defp annotate(nil), do: []

  defp annotate(version) do
    Enum.map(version.steps, fn step ->
      agent_key = step["agent_key"]
      pinned = step["agent_version"]

      live =
        case Definitions.get_agent_by_key(agent_key) do
          nil ->
            nil

          agent ->
            agent
            |> Definitions.versions()
            |> Enum.find(&(&1.id == agent.active_version_id))
            |> case do
              nil -> nil
              found -> found.version
            end
        end

      Map.merge(step, %{
        "live_version" => live,
        "behind?" => is_integer(pinned) and is_integer(live) and live > pinned,
        "missing?" => is_nil(live)
      })
    end)
  end

  # Against the live chain version, through the same dialog an agent's page
  # opens. A chain test runs the runner production runs.
  @impl true
  def handle_event("open_run_tests", _params, socket) do
    {:noreply,
     RunModal.open(socket,
       tab: if(socket.assigns.cases == [], do: :fixture, else: :cases),
       case_ids: Enum.map(socket.assigns.cases, & &1.id),
       targets: Targets.for_chain(socket.assigns.chain)
     )}
  end

  def handle_event("rt_" <> _ = event, params, socket),
    do: RunModal.handle_event(event, params, socket)

  def handle_event("move", %{"agent_key" => agent_key, "direction" => direction}, socket) do
    order = Enum.map(socket.assigns.steps, & &1["agent_key"])
    moved = move(order, agent_key, direction)

    if moved == order do
      {:noreply, socket}
    else
      case Chains.reorder(socket.assigns.chain, moved,
             status: "published",
             changelog: "Reordered #{agent_key}"
           ) do
        {:ok, version} ->
          {:ok, _chain} = activate(socket.assigns.chain, version)

          {:noreply,
           socket
           |> load()
           |> assign(flash_note: "Reordered — this is chain version #{version.version}.")}

        {:error, reason} ->
          {:noreply, assign(socket, flash_note: "Could not reorder: #{inspect(reason)}")}
      end
    end
  end

  defp activate(chain, version), do: Chains.activate(chain, version)

  defp move(order, key, "up") do
    case Enum.find_index(order, &(&1 == key)) do
      nil -> order
      0 -> order
      index -> swap(order, index - 1, index)
    end
  end

  defp move(order, key, "down") do
    case Enum.find_index(order, &(&1 == key)) do
      nil -> order
      index when index == length(order) - 1 -> order
      index -> swap(order, index, index + 1)
    end
  end

  defp swap(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)

    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      title={(@chain && (@chain.name || @chain.key)) || @key}
      subtitle={@chain && @chain.description}
      prefix={@prefix}
      active={:chains}
      subject={@chain && {:chain, @key}}
    >
      <:breadcrumb>
        <a href={Paths.chains(@prefix)}>Chains</a> / {(@chain && (@chain.name || @chain.key)) || @key}
      </:breadcrumb>

      <:actions>
        <button :if={@version} phx-click="open_run_tests">Run Tests</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <RunModal.run_modal
        :if={@rt}
        rt={@rt}
        subject={@subject}
        actor={@actor}
        cases={@cases}
        fixtures={@fixtures}
        runs_href={Paths.testing(@prefix, :chain, @key, ["runs"])}
        new_fixture_href={Paths.testing(@prefix, :chain, @key, ["fixtures", "new"])}
      />

      <div :if={is_nil(@chain)} class="ab-card">
        <p class="ab-empty">No chain adopted under <span class="ab-mono">{@key}</span>.</p>
      </div>

      <div :if={@version} class="ab-card">
        <h2>Live</h2>
        <dl class="ab-kv">
          <dt>Version</dt>
          <dd><span class="ab-pill ok">v{@version.version}</span></dd>
          <dt>Content</dt>
          <dd class="ab-mono">{String.slice(@version.content_hash, 0, 12)}</dd>
          <dt>Steps</dt>
          <dd class="ab-mono">{length(@version.steps)}</dd>
        </dl>
        <p class="ab-empty">
          Each step is pinned to an agent version. Publishing a step's agent does not
          change this chain; republishing the chain does.
        </p>
      </div>

      <div :if={@steps != []} class="ab-card ab-scroll">
        <h2>Steps, in run order</h2>
        <table>
          <thead>
            <tr>
              <th>#</th>
              <th>Step</th>
              <th>Agent</th>
              <th>Pinned</th>
              <th>Runs as</th>
              <th>Order</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={step <- @steps}>
              <td class="ab-mono">{step["position"]}</td>
              <td>{step["name"]}</td>
              <td>
                <a href={Paths.agent(@prefix, step["agent_key"])} class="ab-mono">
                  {step["agent_key"]}
                </a>
              </td>
              <td class="ab-mono">
                <span :if={step["agent_version"]}>v{step["agent_version"]}</span>
                <span :if={is_nil(step["agent_version"])} class="ab-pill warn">follows live</span>
                <span :if={step["behind?"]} class="ab-pill warn">
                  agent is on v{step["live_version"]}
                </span>
                <span :if={step["missing?"]} class="ab-pill err">agent not adopted</span>
              </td>
              <td>
                <span class="ab-pill mute">{step["handoff"] || "accumulate"}</span>
                <span :if={step["gate"]} class="ab-pill warn">gate: {step["gate"]}</span>
                <span :if={step["verify"]} class="ab-pill mute">verify: {step["verify"]}</span>
                <span :if={step["repair"]} class="ab-pill mute">
                  repair ×{step["repair"]["max"] || 1}{if step["repair"]["step"], do: " via #{step["repair"]["step"]}"}
                </span>
                <span :if={step["context"] && step["context"] != []} class="ab-mono ab-desc">
                  needs {Enum.join(step["context"], ", ")}
                </span>
              </td>
              <td>
                <button phx-click="move" phx-value-agent_key={step["agent_key"]} phx-value-direction="up">
                  ↑
                </button>
                <button phx-click="move" phx-value-agent_key={step["agent_key"]} phx-value-direction="down">
                  ↓
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div :if={@chain} class="ab-card">
        <h2>Testing</h2>
        <p class="ab-desc">
          A chain is tested end to end, through the runner production drives: a
          fixture is the first step's input and the context every step reads, a
          case says what has to be true of the last step's answer.
        </p>
        <dl class="ab-kv">
          <dt>Fixtures</dt>
          <dd><a href={Paths.testing(@prefix, :chain, @key, ["fixtures"])}>{length(@fixtures)} fixture(s)</a></dd>
          <dt>Test cases</dt>
          <dd><a href={Paths.testing(@prefix, :chain, @key, ["cases"])}>{length(@cases)} case(s)</a></dd>
          <dt>Last suite run</dt>
          <dd>
            <span :if={is_nil(@last_test_run)} class="ab-empty">none yet</span>
            <a :if={@last_test_run} href={Paths.testing(@prefix, :chain, @key, ["runs"])}>
              <span class={"ab-pill #{if @last_test_run.failed == 0, do: "ok", else: "err"}"}>
                {@last_test_run.passed}/{@last_test_run.total} passed
              </span>
              <span :if={@last_test_run.partial} class="ab-pill warn">partial</span>
            </a>
          </dd>
        </dl>
      </div>

      <div :if={@versions != []} class="ab-card ab-scroll">
        <h2>History</h2>
        <table>
          <thead>
            <tr>
              <th>Version</th>
              <th>Status</th>
              <th>Content</th>
              <th>Changelog</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={version <- @versions}>
              <td class="ab-mono">v{version.version}</td>
              <td>
                <span class={"ab-pill #{if version.status == "published", do: "ok", else: "warn"}"}>
                  {version.status}
                </span>
              </td>
              <td class="ab-mono">{String.slice(version.content_hash, 0, 12)}</td>
              <td>{version.changelog}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end
end

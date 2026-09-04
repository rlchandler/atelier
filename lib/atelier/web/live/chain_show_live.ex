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
  alias Atelier.Web.Paths

  @impl true
  def mount(%{"chain_key" => key}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 2)

    {:ok,
     socket
     |> assign(prefix: prefix, key: key, page_title: key, flash_note: nil)
     |> load()}
  end

  defp load(socket) do
    key = socket.assigns.key
    chain = Chains.get(key)
    version = chain && Chains.active_version(key)

    assign(socket,
      chain: chain,
      version: version,
      versions: (chain && Chains.versions(chain)) || [],
      steps: annotate(version)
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

  @impl true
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

  defp activate(chain, version) do
    chain
    |> Atelier.Schema.Chain.changeset(%{active_version_id: version.id})
    |> Atelier.Config.repo!().update()
  end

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
    >
      <:breadcrumb>
        <a href={Paths.chains(@prefix)}>Chains</a> / {@key}
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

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

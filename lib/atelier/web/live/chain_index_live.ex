defmodule Atelier.Web.ChainIndexLive do
  @moduledoc """
  Every chain, and how many steps each one pins.

  A chain existed in the navigation before it had a list: you could reach one by
  knowing its key and not by looking. The index is what makes "which pipelines
  are there" answerable without reading the adapter.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Chains
  alias Atelier.Web.Paths

  @impl true
  def mount(_params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 1)

    chains =
      Enum.map(Chains.list(), fn chain ->
        version = Chains.active_version(chain.key)

        %{
          key: chain.key,
          name: chain.name || chain.key,
          version: version && version.version,
          steps: (version && length(version.steps)) || 0
        }
      end)

    {:ok, assign(socket, prefix: prefix, chains: chains, page_title: "Chains")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell title="Chains" subtitle="Pipelines that pin a version per step." prefix={@prefix} active={:chains}>
      <div :if={@chains == []} class="ab-card">
        <p class="ab-empty">
          No chains adopted. A chain is a sequence of agents where each step is
          pinned to a version, so "which combination did we ship" has an answer.
        </p>
      </div>

      <div :if={@chains != []} class="ab-card ab-scroll">
        <table>
          <thead>
            <tr>
              <th>Chain</th>
              <th>Live</th>
              <th>Steps</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={chain <- @chains}>
              <td>
                <a href={Paths.chain(@prefix, chain.key)}>{chain.name}</a>
                <div class="ab-mono ab-desc">{chain.key}</div>
              </td>
              <td>
                <span :if={chain.version} class="ab-pill ok">v{chain.version}</span>
                <span :if={is_nil(chain.version)} class="ab-pill mute">none</span>
              </td>
              <td class="ab-mono">{chain.steps}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </.shell>
    """
  end
end

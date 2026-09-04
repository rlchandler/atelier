defmodule Atelier.Web.TransferLive do
  @moduledoc """
  Browse another environment, and choose what to move.

  Selection is the point. A transfer is always an explicit choice of items —
  never an implicit sync-everything — because "make these match" is a sentence
  people say and almost never mean: the differences usually include one somebody
  is midway through and one that should go the other way.

  So this shows what is here against what is there, marks each row identical,
  differing, or only-on-one-side, and moves what you pick.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Environments
  alias Atelier.Transfer.Client
  alias Atelier.Web.Paths

  @impl true
  def mount(_params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 1)

    {:ok,
     assign(socket,
       prefix: prefix,
       page_title: "Environments",
       environments: Environments.list(),
       selected: nil,
       comparison: nil,
       flash_note: nil
     )}
  end

  @impl true
  def handle_event("connect", %{"name" => name}, socket) do
    environment = Environments.get(name)

    case Client.compare(environment) do
      {:ok, comparison} ->
        {:noreply, assign(socket, selected: environment, comparison: comparison, flash_note: nil)}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           selected: environment,
           comparison: nil,
           flash_note: "Could not reach #{name}: #{inspect(reason)}"
         )}
    end
  end

  def handle_event("pull", %{"agent_key" => key}, socket) do
    case Client.pull(socket.assigns.selected, key) do
      {:ok, result} ->
        {:noreply,
         socket
         |> refresh()
         |> assign(
           flash_note:
             "Pulled #{key} as #{result.version.status} v#{result.version.version}. " <>
               "It is a draft — it reaches production through a change request here."
         )}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Pull failed: #{inspect(reason)}")}
    end
  end

  def handle_event("push", %{"agent_key" => key}, socket) do
    case Client.push(socket.assigns.selected, key) do
      {:ok, _body} ->
        {:noreply,
         socket
         |> refresh()
         |> assign(
           flash_note:
             "Pushed #{key} to #{socket.assigns.selected.name}, where it landed as a draft. " <>
               "Somebody there has to approve it."
         )}

      {:error, :read_only_peer} ->
        {:noreply,
         assign(socket,
           flash_note:
             "#{socket.assigns.selected.name} is read-only — it can be pulled from, not pushed to."
         )}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: "Push failed: #{inspect(reason)}")}
    end
  end

  defp refresh(socket) do
    case Client.compare(socket.assigns.selected) do
      {:ok, comparison} -> assign(socket, comparison: comparison)
      _ -> socket
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell title="Environments" prefix={@prefix} active={:environments} subtitle="What they are running, against what we are.">
      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> / environments
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@environments == []} class="ab-card">
        <p class="ab-empty">
          No environments registered. A peer is a name, a URL, and an API key —
          possession of which lets you read its definitions and leave drafts, and
          nothing else.
        </p>
      </div>

      <div :if={@environments != []} class="ab-card">
        <h2>Registered</h2>
        <ul>
          <li :for={environment <- @environments}>
            <button phx-click="connect" phx-value-name={environment.name} class="ab-mono">
              {environment.name}
            </button>
            <span class="ab-pill mute">{environment.label}</span>
            <span :if={environment.read_only} class="ab-pill warn">read-only</span>
            <span class="ab-mono" style="color: var(--ab-ink-2)">{environment.base_url}</span>
          </li>
        </ul>
      </div>

      <div :if={@comparison} class="ab-card ab-scroll">
        <h2>Here against {@selected.name}</h2>
        <table>
          <thead>
            <tr>
              <th>Agent</th>
              <th>Here</th>
              <th>There</th>
              <th>State</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @comparison}>
              <td class="ab-mono">{row["agent_key"]}</td>
              <td class="ab-mono">{version_of(row["here"])}</td>
              <td class="ab-mono">{version_of(row["there"])}</td>
              <td><span class={"ab-pill #{state_class(row["state"])}"}>{row["state"]}</span></td>
              <td>
                <button :if={row["there"]} phx-click="pull" phx-value-agent_key={row["agent_key"]}>
                  Pull
                </button>
                <button
                  :if={row["here"] && !@selected.read_only}
                  phx-click="push"
                  phx-value-agent_key={row["agent_key"]}
                >
                  Push
                </button>
              </td>
            </tr>
          </tbody>
        </table>

        <p class="ab-empty">
          Either direction lands a draft. Nothing here can publish anywhere.
        </p>
      </div>
    </.shell>
    """
  end

  defp version_of(nil), do: "—"
  defp version_of(%{"version" => version}), do: "v#{version}"

  defp state_class("identical"), do: "ok"
  defp state_class("differs"), do: "warn"
  defp state_class(_), do: "mute"
end

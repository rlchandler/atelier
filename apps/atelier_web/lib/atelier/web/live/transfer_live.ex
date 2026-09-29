defmodule Atelier.Web.TransferLive do
  @moduledoc """
  Browse another environment, and choose what to move.

  Selection is the point. A transfer is always an explicit choice of items —
  never an implicit sync-everything — because "make these match" is a sentence
  people say and almost never mean: the differences usually include one somebody
  is midway through and one that should go the other way.

  So this shows what is here against what is there, marks each row identical,
  differing, or only-on-one-side, and moves what you pick.

  ## A file, as well as a peer

  The same screen downloads this database as one bundle and reads one back.
  That is the backup somebody can take without shell access, and the restore
  they can do without one — which is what makes "the database is the only copy
  of these prompts" a decision rather than a hope. A file and a peer carry the
  same format and land under the same restraint: an incoming definition becomes
  a draft, never a publish.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Environments
  alias Atelier.Transfer.Client
  alias Atelier.Web.Paths

  # A bundle is JSON and is read into memory to be decoded, so the cap is about
  # what a LiveView process should hold rather than about what is plausible.
  # A database large enough to exceed it wants `mix atelier.import`.
  @max_bundle_bytes 20_000_000

  @impl true
  def mount(_params, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 1)
    actor = Atelier.Web.Router.actor_from_session(session)

    {:ok,
     socket
     |> assign(
       prefix: prefix,
       page_title: "Environments",
       environments: Environments.list(),
       selected: nil,
       comparison: nil,
       flash_note: nil,
       actor: actor,
       may_draft?: Atelier.Actor.can?(actor, :draft),
       on_conflict: :skip,
       import_result: nil
     )
     |> allow_upload(:bundle,
       accept: ~w(.json),
       max_entries: 1,
       max_file_size: @max_bundle_bytes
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

  def handle_event("on_conflict", %{"on_conflict" => value}, socket) do
    {:noreply, assign(socket, on_conflict: if(value == "draft", do: :draft, else: :skip))}
  end

  def handle_event("validate_bundle", _params, socket), do: {:noreply, socket}

  # Reading a bundle writes to this database, so it needs the permission that
  # opening a draft needs. Nothing here can publish either way.
  def handle_event("import_bundle", _params, %{assigns: %{may_draft?: false}} = socket) do
    {:noreply, assign(socket, flash_note: "Reading a bundle in needs the draft permission.")}
  end

  def handle_event("import_bundle", _params, socket) do
    on_conflict = socket.assigns.on_conflict

    results =
      consume_uploaded_entries(socket, :bundle, fn %{path: path}, _entry ->
        {:ok, path |> File.read!() |> Atelier.import_bundle(on_conflict: on_conflict)}
      end)

    case results do
      [{:ok, result}] ->
        {:noreply, assign(socket, import_result: result, flash_note: nil)}

      [{:error, reason}] ->
        {:noreply, assign(socket, import_result: nil, flash_note: explain(reason))}

      [] ->
        {:noreply, assign(socket, flash_note: "Choose a bundle file first.")}
    end
  end

  defp explain({:unsupported_format, found, known}),
    do:
      "That bundle is format v#{found}; this build reads up to v#{known}. " <>
        "It was written by a newer Atelier, and reading it here would drop what this one does not understand."

  defp explain(:not_a_bundle), do: "That file is not an Atelier bundle."
  defp explain({:unreadable, _}), do: "That file is not valid JSON."
  defp explain(reason), do: "Could not read that bundle: #{inspect(reason)}"

  defp upload_error(:too_large), do: "That file is larger than this screen will read."
  defp upload_error(:not_accepted), do: "A bundle is a .json file."
  defp upload_error(:too_many_files), do: "One bundle at a time."
  defp upload_error(other), do: to_string(other)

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

      <div class="ab-card">
        <h2>A file</h2>
        <p class="ab-desc">
          The whole database as one bundle: agents, compositions, tool and middleware
          contracts, fixtures and cases. The same file <span class="ab-mono">mix atelier.snapshot</span>
          writes, and the same one a migration reads. This is the backup.
        </p>

        <p>
          <a href={Paths.bundle(@prefix)} class="ab-button ab-primary">Download bundle</a>
        </p>

        <h3>Read one in</h3>
        <form phx-submit="import_bundle" phx-change="validate_bundle">
          <.live_file_input upload={@uploads.bundle} />

          <div class="ab-facet">
            <span class="ab-facet-label">An agent this database already has</span>
            <select name="on_conflict" phx-change="on_conflict">
              <option value="skip" selected={@on_conflict == :skip}>Leave it alone</option>
              <option value="draft" selected={@on_conflict == :draft}>
                Open a draft for it, or update the draft already open
              </option>
            </select>
          </div>

          <p :for={entry <- @uploads.bundle.entries} class="ab-mono">
            {entry.client_name}
            <span :for={error <- upload_errors(@uploads.bundle, entry)} class="ab-pill err">
              {upload_error(error)}
            </span>
          </p>

          <button type="submit" class="ab-button" disabled={!@may_draft?}>Read it in</button>
        </form>

        <p class="ab-empty">
          Neither choice publishes. A restored definition reaches production the
          way every other one does: through a change request here. Updating a
          draft somebody already had open does not destroy it — the version it
          replaces stays in that agent's history.
        </p>

        <div :if={@import_result} class="ab-card">
          <p :if={@import_result.written != []}>
            <strong>Written:</strong> <span class="ab-mono">{Enum.join(@import_result.written, ", ")}</span>
          </p>
          <p :if={@import_result.drafted != []}>
            <strong>Landed as drafts:</strong>
            <span class="ab-mono">{Enum.join(@import_result.drafted, ", ")}</span>
          </p>
          <p :if={@import_result.skipped != []}>
            <strong>Already here, left alone:</strong>
            <span class="ab-mono">{Enum.join(@import_result.skipped, ", ")}</span>
          </p>
          <p :if={@import_result.replaced != []}>
            <strong>Landed as drafts, replacing one that was already open:</strong>
            <span class="ab-mono">{Enum.join(@import_result.replaced, ", ")}</span>
            <span class="ab-desc">
              What each replaced is still in that agent's history as a draft version.
            </span>
          </p>
          <p :if={Enum.all?(Map.values(@import_result), &(&1 == []))} class="ab-empty">
            That bundle was empty.
          </p>
        </div>
      </div>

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

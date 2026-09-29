defmodule Atelier.Web.Files do
  @moduledoc """
  A file an agent wrote, offered next to the tool call and read in a modal.

  Two components, shared by the trace timeline and the run transcript: the
  buttons a tool call gets when the host says it wrote files, and the modal
  that shows one. The screen owning the modal handles `view_file` and
  `close_file`; see `Atelier.Files` for what the modal is given.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Atelier.Web.Layouts, only: [modal: 1]

  alias Atelier.Files

  @doc """
  "View main.tf" for each file this call wrote — nothing when it wrote none,
  or when no host module says.

  `values` are extra `phx-value-*` pairs the owning screen needs to find the
  call again, so the modal can show what was written alongside the disk.
  """
  attr(:tool, :string, required: true)
  attr(:arguments, :any, default: nil)
  attr(:result, :any, default: nil)
  attr(:values, :map, default: %{})

  def written(assigns) do
    assigns =
      assign(assigns,
        files: Files.written(assigns.tool, assigns.arguments, assigns.result),
        extra: Map.new(assigns.values, fn {key, value} -> {"phx-value-#{key}", value} end)
      )

    ~H"""
    <div :if={@files != []} class="ab-file-links">
      <button
        :for={file <- @files}
        type="button"
        phx-click="view_file"
        phx-value-path={file.path}
        {@extra}
        title={"Open #{file.path}"}
      >
        View {Path.basename(file.path)}
      </button>
    </div>
    """
  end

  @doc "One file, as `Atelier.Files.open/2` describes it."
  attr(:file, :map, required: true)

  def file_modal(assigns) do
    ~H"""
    <.modal title={@file.name} on_close="close_file" wide>
      <p class="ab-file-meta">
        <span class="ab-mono ab-desc" style="overflow-wrap:anywhere">{@file.path}</span>
      </p>
      <p class="ab-file-meta">
        <span :if={@file.state == :on_disk} class="ab-pill ok">on disk</span>
        <span :if={@file.state == :missing} class="ab-pill warn">not on disk</span>
        <span :if={@file.state == :denied} class="ab-pill warn">not readable from here</span>
        <span :if={@file.state == :unreadable} class="ab-pill err">could not be read</span>
        <span :if={@file.size} class="ab-pill mute">{format_size(@file.size)}</span>
        <span :if={@file.lines} class="ab-pill mute">{@file.lines} lines</span>
        <span :if={@file.differs?} class="ab-pill warn">differs from what this call wrote</span>
        <span :if={@file.truncated?} class="ab-pill warn">showing the first 200 KB</span>
        <span :if={@file.binary?} class="ab-pill mute">binary</span>
      </p>

      <p :if={@file.state != :on_disk and @file.content} class="ab-desc">
        {fallback_note(@file)} This is what the tool was asked to write.
      </p>
      <p :if={@file.state != :on_disk and is_nil(@file.content)} class="ab-empty">
        {fallback_note(@file)} Nothing was captured of what the tool wrote, either.
      </p>
      <p :if={@file.reason} class="ab-mono ab-desc">{@file.reason}</p>

      <pre :if={@file.content} class="ab-prompt ab-file">{@file.content}</pre>
      <p :if={@file.binary?} class="ab-empty">Not text, so there is nothing to show.</p>

      <details :if={@file.differs?} class="ab-var">
        <summary>What this call wrote</summary>
        <pre class="ab-prompt ab-file">{@file.captured}</pre>
      </details>

      <:footer>
        <button type="button" phx-click="close_file" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  defp fallback_note(%{state: :missing}),
    do: "The file is no longer on disk — a run's working directory is cleared when it ends."

  defp fallback_note(%{state: :denied}),
    do: "This path is outside the directories the host lets the builder read."

  defp fallback_note(_file), do: "The file could not be read."

  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp format_size(bytes), do: "#{Float.round(bytes / (1024 * 1024), 1)} MB"
end

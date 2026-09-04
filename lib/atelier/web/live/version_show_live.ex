defmodule Atelier.Web.VersionShowLive do
  @moduledoc """
  One frozen version, exactly as it was stored.

  A version is evidence. This page renders it from the stored definition rather
  than from anything recomputed, so what you read here is what was recorded —
  including the content hash, which is what an approval will eventually bind to.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Web.Definitions.Show
  alias Atelier.Web.Paths

  @impl true
  def mount(%{"agent_key" => key, "version" => version}, session, socket) do
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), 3)
    parsed = String.to_integer(version)

    record = Definitions.get_version(key, parsed)

    definition =
      case record && Definition.from_map(record.definition) do
        {:ok, definition} -> definition
        _ -> nil
      end

    {:ok,
     assign(socket,
       prefix: prefix,
       key: key,
       version: parsed,
       record: record,
       definition: definition,
       page_title: "#{key} v#{parsed}"
     )}
  rescue
    ArgumentError ->
      {:ok,
       assign(socket,
         prefix: Paths.prefix(Map.fetch!(session, "atelier_path"), 3),
         key: key,
         version: version,
         record: nil,
         definition: nil,
         page_title: key
       )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell title={"v#{@version}"} prefix={@prefix} agent_key={@key} active={:versions}>
      <:breadcrumb>
        <a href={Paths.index(@prefix)}>Agents</a> /
        <a href={Paths.agent(@prefix, @key)}>{agent_display_name(@key)}</a> / v{@version}
      </:breadcrumb>

      <div :if={is_nil(@record)} class="ab-card">
        <p class="ab-empty">No such version.</p>
      </div>

      <div :if={@record}>
        <Show.summary definition={@definition}>
          <:meta>
            <h2>Provenance</h2>
            <dl class="ab-kv">
              <dt>Status</dt>
              <dd class="ab-mono">{@record.status}</dd>
              <dt>Origin</dt>
              <dd class="ab-mono">{@record.origin}</dd>
              <dt>Content hash</dt>
              <dd class="ab-mono">{@record.content_hash}</dd>
              <dt :if={@record.source_environment}>Transferred from</dt>
              <dd :if={@record.source_environment} class="ab-mono">
                {@record.source_environment} v{@record.source_version}
              </dd>
              <dt>Recorded</dt>
              <dd class="ab-mono">{@record.inserted_at}</dd>
              <dt :if={@record.changelog}>Changelog</dt>
              <dd :if={@record.changelog}>{@record.changelog}</dd>
            </dl>
          </:meta>
        </Show.summary>

        <Show.definition :if={@definition} definition={@definition} except={[:model, :tools]} />
      </div>
    </.shell>
    """
  end
end

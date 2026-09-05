defmodule Atelier.Web.Definitions.Show do
  @moduledoc """
  Renders a definition in full.

  Shared between the live-version view and the frozen-version view, because they
  are the same thing seen at different moments and rendering them from two
  templates guarantees they eventually disagree.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Definition
  alias Atelier.Middleware
  alias Atelier.Web.Paths

  @doc """
  The compact top card every definition screen opens with: whatever metadata the
  caller puts in the `meta` slot on the left, the model beside it, and the tools
  spanning both underneath.

  `definition` may be `nil` (a version with nothing recorded yet); then only the
  metadata renders, in a single column. Pair it with
  `definition/1` and `except: [:model, :tools]` so the model and tools are not
  repeated below.
  """
  attr(:definition, :any, default: nil)
  attr(:prefix, :string, default: nil, doc: "when set, tools link to their catalog pages")
  slot(:meta, required: true)

  def summary(assigns) do
    ~H"""
    <div class="ab-card">
      <div :if={@definition} class="ab-split">
        <div>{render_slot(@meta)}</div>
        <div><.model_section definition={@definition} /></div>
      </div>

      <div :if={is_nil(@definition)}>{render_slot(@meta)}</div>

      <.tools_section :if={@definition} definition={@definition} prefix={@prefix} />
    </div>
    """
  end

  attr(:definition, Definition, required: true)
  attr(:prefix, :string, default: nil, doc: "when set, tools link to their catalog pages")

  attr(:except, :list,
    default: [],
    doc:
      "sections the caller renders itself and this component should skip, e.g. [:model, :tools]"
  )

  def definition(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>System prompt</h2>
      <pre :if={@definition.system_prompt != ""}>{@definition.system_prompt}</pre>
      <p :if={@definition.system_prompt == ""} class="ab-empty">
        Assembled at runtime — this agent's prompt is built per turn from live state,
        so there is no static text to show.
      </p>
    </div>

    <div :if={:model not in @except} class="ab-card">
      <.model_section definition={@definition} />
    </div>

    <div :if={:tools not in @except} class="ab-card">
      <.tools_section definition={@definition} prefix={@prefix} />
    </div>

    <div :if={@definition.context_variables != []} class="ab-card ab-scroll">
      <h2>Context variables</h2>
      <table>
        <thead>
          <tr>
            <th>Name</th>
            <th>Type</th>
            <th>Required</th>
            <th>Source</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={variable <- @definition.context_variables}>
            <td class="ab-mono">{variable.name}</td>
            <td class="ab-mono">{variable.type}</td>
            <td>
              <span :if={variable.required} class="ab-pill warn">required</span>
              <span :if={!variable.required} class="ab-pill mute">optional</span>
            </td>
            <td>{variable.source || "—"}</td>
          </tr>
        </tbody>
      </table>
    </div>

    <div :if={@definition.middleware != []} class="ab-card">
      <h2>Middleware</h2>
      <ul class="ab-items">
        <li :for={entry <- @definition.middleware}>
          <span class="ab-item-head">
            <span class="ab-mono">{middleware_name(entry)}</span>
            <%!-- Locking is a property of the middleware, not of one agent's
                  mention of it: if a contract says it cannot be left out, that is
                  true everywhere rather than wherever somebody remembered. --%>
            <span :if={locked?(entry)} class="ab-pill err">locked</span>
          </span>
          <span :if={describe(entry)} class="ab-desc">{describe(entry)}</span>
        </li>
      </ul>
    </div>

    <div :if={@definition.output_schema} class="ab-card">
      <h2>Structured output</h2>
      <pre>{Jason.encode!(@definition.output_schema, pretty: true)}</pre>
    </div>
    """
  end

  @doc "The model heading and key-values, without a card wrapper so a caller can compose it."
  attr(:definition, Definition, required: true)

  def model_section(assigns) do
    ~H"""
    <h2>Model</h2>
    <dl class="ab-kv">
      <dt>Model</dt>
      <dd class="ab-mono">
        {[@definition.model["provider"], @definition.model["model"]]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> case do
          [] -> "—"
          parts -> Enum.join(parts, "/")
        end}
      </dd>
      <dt :if={@definition.model["temperature"]}>Temperature</dt>
      <dd :if={@definition.model["temperature"]} class="ab-mono">
        {@definition.model["temperature"]}
      </dd>
      <dt>Fallbacks</dt>
      <dd class="ab-mono">
        {if @definition.fallback_models == [],
          do: "none",
          else: Enum.map_join(@definition.fallback_models, ", ", &"#{&1["provider"]}/#{&1["model"]}")}
      </dd>
    </dl>
    """
  end

  @doc "The tools heading and list, without a card wrapper so a caller can compose it."
  attr(:definition, Definition, required: true)
  attr(:prefix, :string, default: nil, doc: "when set, each tool links to its catalog page")

  def tools_section(assigns) do
    ~H"""
    <h2>Tools</h2>
    <p :if={@definition.tools == []} class="ab-empty">No tools.</p>
    <ul :if={@definition.tools != []} class="ab-mono">
      <li :for={tool <- @definition.tools}>
        <a :if={@prefix} href={Paths.tool(@prefix, tool)}>{tool}</a>
        <span :if={is_nil(@prefix)}>{tool}</span>
      </li>
    </ul>
    """
  end

  defp middleware_name(entry), do: entry |> List.wrap() |> Middleware.names() |> List.first()

  defp contract(entry), do: entry |> middleware_name() |> then(&(&1 && Middleware.get(&1)))

  defp locked?(entry) do
    case contract(entry) do
      nil -> entry["locked"] == true
      contract -> contract.locked
    end
  end

  defp describe(entry) do
    case contract(entry) do
      nil -> entry["reason"]
      contract -> contract.description || entry["reason"]
    end
  end
end

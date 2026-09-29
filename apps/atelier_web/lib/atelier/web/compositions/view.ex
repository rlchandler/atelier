defmodule Atelier.Web.Compositions.View do
  @moduledoc """
  How a composition's nodes are shown: the table, read-only on its page and
  editable on its draft, and the dialog that edits one node's settings.

  The dialog is built from the pattern's own `settings/0` rather than from a
  list of fields this module knows. A pattern with a setting nothing else has
  gets a form for it without a screen being written, which is the whole point
  of asking the pattern instead of hard-coding the chain's five keys.

  Function components rather than a LiveView, because two screens show the same
  table and two templates showing the same thing eventually disagree.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Atelier.Web.Layouts, only: [modal: 1]

  alias Atelier.Compositions
  alias Atelier.Compositions.Condition
  alias Atelier.Compositions.Topology
  alias Atelier.Definitions
  alias Atelier.Engine.Host
  alias Atelier.Schema.CompositionVersion
  alias Atelier.Web.Paths

  @doc """
  Each node, plus whether its agent has moved on since the composition pinned
  it.

  A pin that has fallen behind is not an error — it is the normal state after
  somebody publishes an agent — but it is the thing you came here to find out.
  """
  @spec annotate(CompositionVersion.t() | nil) :: [map()]
  def annotate(nil), do: []

  def annotate(%CompositionVersion{} = version) do
    version.topology
    |> Topology.nodes()
    |> Enum.with_index(1)
    |> Enum.map(fn {node, position} ->
      pinned = node["agent_version"]
      live = live_version_number(node["agent_key"])

      Map.merge(node, %{
        "position" => position,
        "live_version" => live,
        "behind?" => is_integer(pinned) and is_integer(live) and live > pinned,
        "missing?" => is_nil(live)
      })
    end)
  end

  @doc "The same annotation over an authored form, for the draft screen."
  @spec annotate_authored(list()) :: [map()]
  def annotate_authored(authored) when is_list(authored) do
    annotate(%CompositionVersion{topology: %{"nodes" => authored}})
  end

  defp live_version_number(agent_key) do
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
  end

  @doc "The nodes in run order; with `editable`, the controls that change the draft."
  attr(:nodes, :list, required: true)
  attr(:prefix, :string, required: true)
  attr(:editable, :boolean, default: false)

  def nodes_table(assigns) do
    ~H"""
    <table>
      <thead>
        <tr>
          <th class="ab-col-num">#</th>
          <th>Node</th>
          <th>Agent</th>
          <th class="ab-col-ver">Pinned</th>
          <th>Runs as</th>
          <th :if={@editable}>Edit</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={node <- @nodes}>
          <td class="ab-mono ab-col-num">{node["position"]}</td>
          <td>
            {node["label"]}
            <%!-- The id is the identity: a run row, a trace and an assertion
            all name it, and it is what survives a relabelling. --%>
            <div class="ab-mono ab-desc">{node["id"]}</div>
          </td>
          <td>
            <a href={Paths.agent(@prefix, node["agent_key"])} class="ab-mono">
              {node["agent_key"]}
            </a>
          </td>
          <td class="ab-mono ab-col-ver">
            <span :if={node["agent_version"]}>v{node["agent_version"]}</span>
            <span :if={is_nil(node["agent_version"])} class="ab-pill warn">follows live</span>
            <span :if={node["behind?"]} class="ab-pill warn">
              agent is on v{node["live_version"]}
            </span>
            <span :if={node["missing?"]} class="ab-pill err">no such agent</span>
          </td>
          <td>
            <span class="ab-pill mute">{node["handoff"] || "accumulate"}</span>
            <span :if={node["gate"]} class="ab-pill warn">gate: {node["gate"]}</span>
            <span :if={node["verify"]} class="ab-pill mute">verify: {node["verify"]}</span>
            <span :if={node["repair"]} class="ab-pill mute">
              repair ×{node["repair"]["max"] || 1}
            </span>
            <span :if={node["context"] && node["context"] != []} class="ab-mono ab-desc ab-needs">
              Needs: {Enum.join(node["context"], ", ")}
            </span>
          </td>
          <td :if={@editable}>
            <span class="ab-row ab-holder">
              <button phx-click="move" phx-value-position={node["position"]} phx-value-direction="up" title="Move up">
                ↑
              </button>
              <button phx-click="move" phx-value-position={node["position"]} phx-value-direction="down" title="Move down">
                ↓
              </button>
              <button phx-click="edit_node" phx-value-position={node["position"]} title="Settings" class="ab-gear">
                ⚙️
              </button>
              <button phx-click="remove_node" phx-value-position={node["position"]} class="ab-danger" title="Remove">
                ✕
              </button>
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  Each edge, with the labels at both ends and what it routes on.

  By label rather than by id: a person reading an arrangement is reading names,
  and the ids are in the node table one panel up for when they are needed.
  """
  @spec edges(CompositionVersion.t() | nil) :: [map()]
  def edges(nil), do: []

  def edges(%CompositionVersion{} = version) do
    labels =
      version.topology
      |> Topology.nodes()
      |> Map.new(&{&1["id"], &1["label"] || &1["id"]})

    for edge <- Topology.edges(version.topology) do
      %{
        "from" => edge["from"],
        "to" => edge["to"],
        "from_label" => Map.get(labels, edge["from"], edge["from"]),
        "to_label" => Map.get(labels, edge["to"], edge["to"]),
        "when" => edge["when"],
        "condition" => describe_condition(edge["when"])
      }
    end
  end

  defp describe_condition(nil), do: "always"
  defp describe_condition(%{"otherwise" => true}), do: "otherwise"

  defp describe_condition(%{"key" => key} = condition) do
    case Condition.form(condition) do
      "equals" ->
        "when #{key} is #{inspect(condition["equals"])}"

      "in" ->
        "when #{key} is one of #{Enum.join(condition["in"], ", ")}"

      "matches" ->
        "when #{key} matches /#{condition["matches"]}/"

      "present" ->
        if condition["present"], do: "when #{key} was written", else: "when #{key} was not"

      _other ->
        "always"
    end
  end

  defp describe_condition(_condition), do: "always"

  @doc "The edges, and the control that removes one."
  attr(:edges, :list, required: true)
  attr(:editable, :boolean, default: false)

  def edges_table(assigns) do
    ~H"""
    <p :if={@edges == []} class="ab-empty">
      No edges. One node runs, and nothing follows it.
    </p>

    <table :if={@edges != []}>
      <thead>
        <tr>
          <th>From</th>
          <th>To</th>
          <th>Taken</th>
          <th :if={@editable}></th>
        </tr>
      </thead>
      <tbody>
        <tr :for={edge <- @edges}>
          <td>{edge["from_label"]}</td>
          <td>{edge["to_label"]}</td>
          <td>
            <span class={"ab-pill #{if edge["when"], do: "warn", else: "mute"}"}>
              {edge["condition"]}
            </span>
          </td>
          <td :if={@editable}>
            <button
              phx-click="disconnect"
              phx-value-from={edge["from"]}
              phx-value-to={edge["to"]}
              class="ab-danger"
              title="Remove this edge"
            >
              ✕
            </button>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  @doc """
  One node's settings, edited in a dialog and saved to the draft.

  Every field comes from the pattern. `pin` and `verify` are rendered as
  selects whatever the pattern called their type, because the options are facts
  about this database — which versions exist, which checks the host implements
  — and typing a version number that is not there is not an edit anybody meant.
  """
  attr(:node, :map, required: true)
  attr(:pattern, :string, required: true)
  attr(:agents, :list, required: true)

  def node_modal(assigns) do
    agent = Enum.find(assigns.agents, &(&1.key == assigns.node["agent_key"]))

    assigns =
      assign(assigns,
        pins: published_versions(agent),
        verifications: verifications(assigns.node["verify"]),
        settings: Compositions.settings(assigns.pattern)
      )

    ~H"""
    <.modal title={"#{@node["position"]} · #{@node["label"]}"} on_close="close_modal">
      <form phx-submit="save_node" id={"node-form-#{@node["position"]}"}>
        <input type="hidden" name="position" value={@node["position"]} />

        <label class="ab-field">
          <span>Label</span>
          <input name="label" value={@node["label"]} />
        </label>

        <div :for={setting <- @settings}>
          <label :if={setting.key == "pin"} class="ab-field">
            <span>{setting.label}</span>
            <select name="pin">
              <option value="live" selected={is_nil(@node["agent_version"])}>
                follow the agent's live version
              </option>
              <option
                :for={{number, live?} <- @pins}
                value={number}
                selected={@node["agent_version"] == number}
              >
                v{number}{if live?, do: " (live)"}
              </option>
            </select>
          </label>

          <label :if={setting.key == "verify"} class="ab-field">
            <span>{setting.label}</span>
            <select :if={@verifications != []} name="verify">
              <option value="" selected={is_nil(@node["verify"])}>none</option>
              <option
                :for={check <- @verifications}
                value={check.name}
                selected={@node["verify"] == check.name}
              >
                {check.name} — {check.description}
              </option>
            </select>
            <input
              :if={@verifications == []}
              name="verify"
              value={@node["verify"]}
              placeholder="a check the host runs on this node's answer"
            />
          </label>

          <label :if={setting.key == "repair_max"} class="ab-field">
            <span>{setting.label}</span>
            <input
              name="repair_max"
              type="number"
              min="0"
              value={(@node["repair"] || %{})["max"]}
              placeholder="times"
            />
          </label>

          <label :if={setting.key == "context"} class="ab-field">
            <span>{setting.label}</span>
            <input
              name="context"
              value={Enum.join(@node["context"] || [], ", ")}
              placeholder={setting[:hint]}
            />
          </label>

          <label :if={setting.type == :select and setting.key not in ~w(pin verify)} class="ab-field">
            <span>{setting.label}</span>
            <select name={setting.key}>
              <option
                :for={{value, label} <- setting.options}
                value={value}
                selected={@node[setting.key] == value}
              >
                {label}
              </option>
            </select>
          </label>

          <label
            :if={setting.type == :text and setting.key not in ~w(pin verify context)}
            class="ab-field"
          >
            <span>{setting.label}</span>
            <input name={setting.key} value={@node[setting.key]} placeholder={setting[:hint]} />
          </label>
        </div>
      </form>

      <:footer>
        <button type="button" phx-click="close_modal">Cancel</button>
        <button type="submit" form={"node-form-#{@node["position"]}"} class="ab-primary">
          Save to draft
        </button>
      </:footer>
    </.modal>
    """
  end

  defp published_versions(nil), do: []

  defp published_versions(agent) do
    agent
    |> Definitions.versions()
    |> Enum.filter(&(&1.status == "published"))
    |> Enum.map(fn version -> {version.version, version.id == agent.active_version_id} end)
  end

  # A name the host no longer offers stays selectable, so opening the dialog
  # does not silently drop it; the publish gate names it instead.
  defp verifications(current) do
    offered = Host.verifications()

    if is_binary(current) and not Enum.any?(offered, &(&1.name == current)),
      do: offered ++ [%{name: current, description: "not a check this host offers"}],
      else: offered
  end
end

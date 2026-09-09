defmodule Atelier.Web.Chains.View do
  @moduledoc """
  How a chain's steps are shown: the table, read-only on the chain's page and
  editable on its draft, and the dialog that edits one step's settings.

  Function components rather than a LiveView, because two screens show the
  same table and two templates showing the same thing eventually disagree.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Atelier.Web.Layouts, only: [modal: 1]

  alias Atelier.Chains.Host
  alias Atelier.Definitions
  alias Atelier.Schema.ChainVersion
  alias Atelier.Web.Paths

  @doc """
  Each step, plus whether its agent has moved on since the chain pinned it.

  A pin that has fallen behind is not an error — it is the normal state after
  someone publishes a step — but it is the thing you came here to find out.
  """
  @spec annotate(ChainVersion.t() | nil) :: [map()]
  def annotate(nil), do: []

  def annotate(%ChainVersion{steps: steps}) do
    Enum.map(steps, fn step ->
      pinned = step["agent_version"]
      live = live_version_number(step["agent_key"])

      Map.merge(step, %{
        "live_version" => live,
        "behind?" => is_integer(pinned) and is_integer(live) and live > pinned,
        "missing?" => is_nil(live)
      })
    end)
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

  @doc "The steps in run order; with `editable`, the controls that change the draft."
  attr(:steps, :list, required: true)
  attr(:prefix, :string, required: true)
  attr(:editable, :boolean, default: false)

  def steps_table(assigns) do
    ~H"""
    <table>
      <thead>
        <tr>
          <th class="ab-col-num">#</th>
          <th>Step</th>
          <th>Agent</th>
          <th class="ab-col-ver">Pinned</th>
          <th>Runs as</th>
          <th :if={@editable}>Edit</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={step <- @steps}>
          <td class="ab-mono ab-col-num">{step["position"]}</td>
          <td>{step["name"]}</td>
          <td>
            <a href={Paths.agent(@prefix, step["agent_key"])} class="ab-mono">
              {step["agent_key"]}
            </a>
          </td>
          <td class="ab-mono ab-col-ver">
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
            <span :if={step["repair"]} class="ab-pill mute ab-clip" title={repair_text(step["repair"])}>
              {repair_text(step["repair"])}
            </span>
            <span :if={step["context"] && step["context"] != []} class="ab-mono ab-desc ab-needs">
              Needs: {Enum.join(step["context"], ", ")}
            </span>
          </td>
          <td :if={@editable}>
            <span class="ab-row ab-holder">
              <button phx-click="move" phx-value-position={step["position"]} phx-value-direction="up" title="Move up">
                ↑
              </button>
              <button phx-click="move" phx-value-position={step["position"]} phx-value-direction="down" title="Move down">
                ↓
              </button>
              <button phx-click="edit_step" phx-value-position={step["position"]} title="Settings" class="ab-gear">
                ⚙️
              </button>
              <button phx-click="remove_step" phx-value-position={step["position"]} class="ab-danger" title="Remove">
                ✕
              </button>
            </span>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # The repair policy as one line — retries, and the step they run through — for
  # both the pill's text and its full-value tooltip when the pill is truncated.
  defp repair_text(repair) do
    via = if repair["step"], do: " via #{repair["step"]}", else: ""
    "repair ×#{repair["max"] || 1}#{via}"
  end

  @doc "One step's settings, edited in a dialog and saved to the draft."
  attr(:step, :map, required: true)
  attr(:steps, :list, required: true)
  attr(:agents, :list, required: true)

  def step_modal(assigns) do
    agent = Enum.find(assigns.agents, &(&1.key == assigns.step["agent_key"]))

    pins =
      case agent do
        nil ->
          []

        agent ->
          agent
          |> Definitions.versions()
          |> Enum.filter(&(&1.status == "published"))
          |> Enum.map(fn version -> {version.version, version.id == agent.active_version_id} end)
      end

    verifications = Host.verifications()
    current = assigns.step["verify"]

    # A name the host no longer offers stays selectable, so opening the
    # dialog does not silently drop it; the publish gate names it instead.
    verifications =
      if is_binary(current) and not Enum.any?(verifications, &(&1.name == current)),
        do: verifications ++ [%{name: current, description: "not a check this host offers"}],
        else: verifications

    assigns =
      assign(assigns,
        pins: pins,
        repair: assigns.step["repair"] || %{},
        verifications: verifications,
        others: Enum.reject(assigns.steps, &(&1["position"] == assigns.step["position"]))
      )

    ~H"""
    <.modal title={"Step #{@step["position"]} · #{@step["name"]}"} on_close="close_modal">
      <form phx-submit="save_step" id={"step-form-#{@step["position"]}"}>
        <input type="hidden" name="position" value={@step["position"]} />

        <label class="ab-field">
          <span>Name</span>
          <input name="name" value={@step["name"]} />
        </label>

        <label class="ab-field">
          <span>Agent version</span>
          <select name="pin">
            <option value="live" selected={is_nil(@step["agent_version"])}>follow the agent's live version</option>
            <option :for={{number, live?} <- @pins} value={number} selected={@step["agent_version"] == number}>
              v{number}{if live?, do: " (live)"}
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Hand-off</span>
          <select name="handoff">
            <option value="" selected={is_nil(@step["handoff"])}>accumulate (default) — the next step reads every step so far</option>
            <option :for={handoff <- ChainVersion.handoffs()} value={handoff} selected={@step["handoff"] == handoff}>
              {handoff}{if handoff == "last_message", do: " — the next step reads only this step's answer"}
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Gate</span>
          <select name="gate">
            <option value="" selected={is_nil(@step["gate"])}>none</option>
            <option :for={gate <- ChainVersion.gates()} value={gate} selected={@step["gate"] == gate}>
              {gate} — pause for a person before this step runs
            </option>
          </select>
        </label>

        <label class="ab-field">
          <span>Verify</span>
          <select :if={@verifications != []} name="verify">
            <option value="" selected={is_nil(@step["verify"])}>none</option>
            <option :for={check <- @verifications} value={check.name} selected={@step["verify"] == check.name}>
              {check.name} — {check.description}
            </option>
          </select>
          <input :if={@verifications == []} name="verify" value={@step["verify"]} placeholder="a check the host runs on this step's answer" />
        </label>

        <div class="ab-row">
          <label class="ab-field">
            <span>Repair, at most</span>
            <input name="repair_max" type="number" min="0" value={@repair["max"]} placeholder="times" />
          </label>
          <label class="ab-field">
            <span>Repair via step</span>
            <select name="repair_step">
              <option value="" selected={is_nil(@repair["step"])}>this step</option>
              <option :for={other <- @others} value={other["name"]} selected={@repair["step"] == other["name"]}>
                {other["name"]}
              </option>
            </select>
          </label>
        </div>
        <p class="ab-desc" style="padding-left:0">
          When the verification fails, the chain sends the failure to the repair step and
          runs again, up to this many times, before the run fails.
        </p>

        <label class="ab-field">
          <span>Context variables</span>
          <input name="context" value={Enum.join(@step["context"] || [], ", ")} placeholder="names the host supplies, comma-separated" />
        </label>
      </form>

      <:footer>
        <button type="button" phx-click="close_modal">Cancel</button>
        <button type="submit" form={"step-form-#{@step["position"]}"} class="ab-primary">Save to draft</button>
      </:footer>
    </.modal>
    """
  end
end

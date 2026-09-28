defmodule Atelier.Web.Testing.RunModal do
  @moduledoc """
  The run dialog: pick what to run and what to run it against, then run it.

  Two tabs. **Cases** runs a selection of the subject's test cases as a suite
  run — partial when it is not all of them. **Fixture** runs one saved input,
  and asks for the mode every time, because a mode is a property of what you
  are asserting and a fixture asserts nothing.

  The same dialog opens from the testing screens, the draft editor, and a
  version's page; only the **targets** differ. The draft editor offers its
  unsaved working copy, a version page offers that version, and the testing
  screens offer the draft and every version. That is what "run without leaving
  the thing you are looking at" means, and why this is one module rather than
  three copies of a form.

  State lives under `socket.assigns.rt`, nil while closed. A LiveView opens it
  with `open/2`, routes every `"rt_*"` event to `handle_event/3`, and renders
  `run_modal/1`.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Atelier.Web.Layouts, only: [modal: 1]

  alias Atelier.Runs
  alias Atelier.Runtime
  alias Atelier.Subject
  alias Atelier.Tests.Runner
  alias Atelier.Web.Testing.RunsView
  alias Atelier.Web.Testing.Stubs
  alias Atelier.Web.Testing.Targets

  @doc """
  Open the dialog.

  Options: `:tab` (`:cases` or `:fixture`), `:targets` (a list of
  `Atelier.Web.Testing.Targets`), `:case_ids`, `:fixture_id`, and `:after_run`,
  a function of the socket and the result called once something ran — the
  screen behind the dialog uses it to refresh.
  """
  def open(socket, opts) do
    targets = Keyword.get(opts, :targets, [])

    Phoenix.Component.assign(socket,
      rt: %{
        tab: Keyword.get(opts, :tab, :cases),
        targets: targets,
        target: 0,
        case_ids: Keyword.get(opts, :case_ids, []),
        fixture_id: Keyword.get(opts, :fixture_id),
        mode: default_mode(socket.assigns[:subject]),
        stubs: %{},
        result: nil,
        note: nil,
        after_run: Keyword.get(opts, :after_run)
      }
    )
  end

  @doc "Close it."
  def close(socket), do: Phoenix.Component.assign(socket, rt: nil)

  defp default_mode(%Subject{kind: :tool}), do: :schema
  defp default_mode(_), do: :replay

  ## Events -------------------------------------------------------------------

  @doc "Every `rt_*` event."
  def handle_event("rt_close", _params, socket), do: {:noreply, close(socket)}

  def handle_event("rt_tab", %{"tab" => tab}, socket),
    do: {:noreply, put(socket, %{tab: String.to_existing_atom(tab), result: nil, note: nil})}

  def handle_event("rt_target", %{"target" => index}, socket) do
    {:noreply, put(socket, %{target: String.to_integer(index), result: nil})}
  end

  def handle_event("rt_toggle_case", %{"id" => id}, socket) do
    ids = socket.assigns.rt.case_ids
    ids = if id in ids, do: List.delete(ids, id), else: ids ++ [id]
    {:noreply, put(socket, %{case_ids: ids})}
  end

  def handle_event("rt_all_cases", _params, socket) do
    {:noreply, put(socket, %{case_ids: Enum.map(socket.assigns.cases, & &1.id)})}
  end

  def handle_event("rt_no_cases", _params, socket), do: {:noreply, put(socket, %{case_ids: []})}

  def handle_event("rt_fixture", %{"fixture_id" => id}, socket),
    do: {:noreply, put(socket, %{fixture_id: blank_to_nil(id), result: nil})}

  def handle_event("rt_mode", %{"mode" => mode}, socket),
    do: {:noreply, put(socket, %{mode: String.to_existing_atom(mode)})}

  def handle_event("rt_change", params, socket) do
    rt = socket.assigns.rt

    changes = %{
      fixture_id: blank_to_nil(params["fixture_id"] || rt.fixture_id),
      mode: (params["mode"] && String.to_existing_atom(params["mode"])) || rt.mode,
      stubs: Stubs.from_params(params["stubs"], rt.stubs),
      target: (params["target"] && String.to_integer(params["target"])) || rt.target
    }

    {:noreply, put(socket, changes)}
  end

  # The submit carries the form's values too — a test, or a browser that never
  # fired a change — so they are folded in before anything runs.
  def handle_event("rt_run", params, socket) do
    {:noreply, socket} = handle_event("rt_change", params, socket)
    rt = socket.assigns.rt
    target = Targets.at(rt.targets, rt.target)

    cond do
      is_nil(target) ->
        {:noreply, put(socket, %{note: "Nothing to run against."})}

      rt.tab == :cases and rt.case_ids == [] ->
        {:noreply, put(socket, %{note: "Pick at least one case."})}

      rt.tab == :fixture and is_nil(rt.fixture_id) ->
        {:noreply, put(socket, %{note: "Pick a fixture."})}

      true ->
        run(socket, rt, target)
    end
  end

  defp run(socket, %{tab: :cases} = rt, target) do
    subject = socket.assigns.subject

    result =
      Runner.run_suite(subject, target.definition,
        case_ids: rt.case_ids,
        version_id: target.version_id,
        target: target.target,
        actor: socket.assigns[:actor]
      )

    case result do
      {:ok, test_run} ->
        {:noreply, ran(socket, {:suite, test_run}, RunsView.suite_summary(test_run))}

      {:error, {:over_budget, over}} ->
        {:noreply, put(socket, %{note: Atelier.Tests.Budget.explain(over)})}

      {:error, reason} ->
        {:noreply, put(socket, %{note: "Could not run: #{inspect(reason)}"})}
    end
  end

  defp run(socket, %{tab: :fixture} = rt, target) do
    subject = socket.assigns.subject
    fixture = Atelier.Fixtures.get(rt.fixture_id)

    case run_fixture(
           subject,
           target,
           fixture,
           rt.mode,
           Stubs.decode(rt.stubs),
           socket.assigns[:actor]
         ) do
      {:ok, run} ->
        {:noreply, ran(socket, {:run, run}, "Run #{run.seq} recorded — #{run.status}.")}

      {:error, reason} when is_binary(reason) ->
        {:noreply, put(socket, %{note: reason})}

      {:error, reason} ->
        {:noreply, put(socket, %{note: "Could not run: #{inspect(reason)}"})}
    end
  end

  defp run_fixture(%Subject{kind: :tool}, target, fixture, mode, _stubs, _actor) do
    Atelier.Tools.Invocation.run_fixture(fixture, target, mode: mode)
  end

  defp run_fixture(%Subject{kind: :composition}, target, fixture, mode, stubs, actor) do
    Atelier.Engine.run(target.definition, fixture,
      mode: mode,
      tool_stubs: stubs,
      target: target.target,
      actor: actor
    )
  end

  defp run_fixture(subject, target, fixture, mode, stubs, actor) do
    Runs.run(subject, target.definition, fixture,
      mode: mode,
      tool_stubs: stubs,
      version_id: target.version_id,
      target: target.target,
      actor: actor
    )
  end

  defp ran(socket, result, note) do
    socket = put(socket, %{result: result, note: note})

    case socket.assigns.rt.after_run do
      nil -> socket
      fun when is_function(fun, 2) -> fun.(socket, result)
    end
  end

  defp put(socket, changes),
    do: Phoenix.Component.assign(socket, rt: Map.merge(socket.assigns.rt, changes))

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  # The tools a stubbed run may call: the target definition's, from the
  # catalog. A composition's are every step's, since any step may call its own.
  defp stub_tools(nil, _subject), do: []

  defp stub_tools(%{definition: %Atelier.Definition{} = definition}, _subject),
    do: Atelier.Web.Testing.Messages.tools_for(definition.tools, Atelier.Tools.list())

  defp stub_tools(%{definition: %Atelier.Schema.CompositionVersion{} = version}, _subject) do
    steps = Atelier.Compositions.Topology.nodes(version.topology)

    names =
      steps
      |> Enum.flat_map(fn step ->
        case Atelier.Compositions.resolve_node(version, step) do
          {:ok, %Atelier.Definition{tools: tools}} -> List.wrap(tools)
          _ -> []
        end
      end)
      |> Enum.uniq()

    Atelier.Web.Testing.Messages.tools_for(names, Atelier.Tools.list())
  end

  defp stub_tools(_target, _subject), do: []

  ## Modes --------------------------------------------------------------------

  @doc """
  The modes this subject can be run in, each with why it is not offered when
  it is not. A radio you can pick and then be refused for is a worse way to
  say no.
  """
  def modes(%Subject{kind: :tool}, target, _actor) do
    contract = target && target.definition

    invoke_refusal =
      cond do
        is_nil(contract) -> "no contract"
        Atelier.Tools.invocable?(contract) -> nil
        true -> "not read-only and no declared sandbox, so it cannot be run from here"
      end

    [
      {:schema, "Check the contract only — nothing runs", nil},
      {:invoke, "Run the implementation", invoke_refusal}
    ]
  end

  def modes(_subject, target, actor) do
    definition = target && target.definition

    [
      {:replay, "Replay — one call, no agent", supported(:replay)},
      {:stubbed, "Run the agent, tools stubbed", supported(:stubbed)},
      {:integration, "Run the agent, tools for real",
       supported(:integration) ||
         (definition && Runs.refuse(definition, :integration, actor: actor))}
    ]
  end

  defp supported(mode),
    do: if(Runtime.supports?(mode), do: nil, else: "this node cannot run in #{mode} mode")

  def mode_note(:replay),
    do:
      "One request to the model and one response. No middleware, no second turn, " <>
        "and nothing executed — the cheapest way to see what a prompt does."

  def mode_note(:stubbed),
    do:
      "The real agent, with its middleware and as many turns as it takes. Every " <>
        "tool call is answered from the stubs below rather than executed, so " <>
        "nothing happens outside this page."

  def mode_note(:integration),
    do:
      "The real agent, executing its tools for real. Only tools that are " <>
        "read-only or declare a sandbox can run at all."

  def mode_note(:schema), do: "Whether the contract accepts these arguments. Executes nothing."

  def mode_note(:invoke),
    do: "Calls the implementation with these arguments and records what came back."

  def mode_note(_), do: ""

  ## Rendering ----------------------------------------------------------------

  attr(:rt, :map, required: true)
  attr(:subject, :any, required: true)
  attr(:actor, :any, default: nil)
  attr(:cases, :list, default: [])
  attr(:fixtures, :list, default: [])
  attr(:runs_href, :string, default: nil)

  attr(:new_fixture_href, :string,
    default: nil,
    doc: "when set, a 'New fixture' create link shows"
  )

  def run_modal(assigns) do
    target = Targets.at(assigns.rt.targets, assigns.rt.target)

    assigns =
      assign(assigns, target: target, modes: modes(assigns.subject, target, assigns.actor))

    ~H"""
    <.modal title="Run" on_close="rt_close">
      <p class="ab-desc" style="margin-bottom:.6rem">
        Run the agent to see what it does — against your saved test cases, or a single fixture.
        This only produces a run record; it does not change your draft or save a fixture.
      </p>

      <div class="ab-row" style="margin-bottom:.6rem">
        <button type="button" phx-click="rt_tab" phx-value-tab="cases" class={if @rt.tab == :cases, do: "ab-primary", else: ""}>
          Test suite
        </button>
        <button type="button" phx-click="rt_tab" phx-value-tab="fixture" class={if @rt.tab == :fixture, do: "ab-primary", else: ""}>
          One fixture
        </button>
      </div>

      <form phx-change="rt_change" phx-submit="rt_run">
        <div class="ab-facet">
          <span class="ab-facet-label">Against</span>
          <span :if={length(@rt.targets) == 1} class="ab-mono">{@target && @target.label}</span>
          <select :if={length(@rt.targets) > 1} name="target">
            <option :for={{target, index} <- Enum.with_index(@rt.targets)} value={index} selected={index == @rt.target}>
              {target.label}
            </option>
          </select>
          <span :if={@rt.targets == []} class="ab-empty">nothing to run against</span>
        </div>

        <%= if @rt.tab == :cases do %>
          <p :if={@cases == []} class="ab-empty">No test cases yet.</p>
          <div :if={@cases != []} class="ab-row" style="margin:.4rem 0">
            <button type="button" phx-click="rt_all_cases">All</button>
            <button type="button" phx-click="rt_no_cases">None</button>
            <span class="ab-desc">{length(@rt.case_ids)} of {length(@cases)} selected</span>
          </div>
          <ul :if={@cases != []} class="ab-items">
            <li :for={test_case <- @cases}>
              <label class="ab-check">
                <input type="checkbox" checked={test_case.id in @rt.case_ids} phx-click="rt_toggle_case" phx-value-id={test_case.id} />
                <span>{test_case.name}</span>
              </label>
              <span class="ab-pill mute">{test_case.test_class}</span>
              <span :if={test_case.required} class="ab-pill err">required</span>
            </li>
          </ul>
        <% else %>
          <div class="ab-facet">
            <span class="ab-facet-label">Fixture</span>
            <select name="fixture_id">
              <option value="">— pick one —</option>
              <option :for={fixture <- @fixtures} value={fixture.id} selected={fixture.id == @rt.fixture_id}>
                {fixture.name}
              </option>
            </select>
            <a :if={@new_fixture_href} href={@new_fixture_href} class="ab-button">New fixture</a>
          </div>
          <p :if={@fixtures == []} class="ab-desc">
            No fixtures yet — create one to run the agent against a saved input.
          </p>

          <div class="ab-facet">
            <span class="ab-facet-label">Mode</span>
            <div class="ab-radio-list">
              <label :for={{mode, label, refusal} <- @modes} class="ab-check" title={refusal}>
                <input type="radio" name="mode" value={mode} checked={@rt.mode == mode} disabled={not is_nil(refusal)} />
                <span>{label}</span>
                <span :if={refusal} class="ab-pill err">{refusal}</span>
              </label>
            </div>
          </div>
          <p class="ab-desc">{mode_note(@rt.mode)}</p>

          <div :if={@rt.mode == :stubbed}>
            <span class="ab-facet-label">Tool stubs</span>
            <Stubs.stub_fields tools={stub_tools(@target, @subject)} boxes={@rt.stubs} />
          </div>
        <% end %>

        <p :if={@rt.note} class="ab-desc"><strong>{@rt.note}</strong></p>

        <div class="ab-row" style="margin-top:.6rem">
          <button type="submit" class="ab-primary">
            {if @rt.tab == :cases, do: "Run test suite", else: "Run fixture"}
          </button>
          <a :if={@runs_href} href={@runs_href}>See All Runs</a>
        </div>
      </form>

      <div :if={@rt.result} class="ab-var" style="margin-top:.8rem">
        <%= case @rt.result do %>
          <% {:suite, test_run} -> %>
            <RunsView.suite_result test_run={test_run} cases={@cases} />
          <% {:run, run} -> %>
            <dl class="ab-kv">
              <dt>Run</dt>
              <dd class="ab-mono">#{run.seq} · {run.label} · {run.status}</dd>
              <dt :if={run.error}>Error</dt>
              <dd :if={run.error} class="ab-mono">{run.error}</dd>
              <dt>Response</dt>
              <dd><pre class="ab-prompt">{Atelier.Schema.Run.response_text(run)}</pre></dd>
            </dl>
        <% end %>
      </div>

      <:footer>
        <button type="button" phx-click="rt_close">Close</button>
      </:footer>
    </.modal>
    """
  end
end

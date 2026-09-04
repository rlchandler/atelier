defmodule Atelier.Web.ToolCatalogLive do
  @moduledoc """
  The tool catalog: what the model can be offered, and what backs each one.

  Four screens rather than one page that grew panels. The list, one tool, the
  form for a new one, and the form for editing an existing one — each with its
  own address, so "show me `run_infracost`" is a link somebody can send.

  It was one page, and every complaint about it came from that. Clicking a tool
  revealed a panel eight hundred pixels below the fold, so the click read as
  broken. Starting a new contract left the previously-selected tool's panel
  rendered underneath the blank form, so a new contract looked like it had
  loaded somebody else's. And the button that started one sat inside a paragraph
  explaining what a contract is, which is not where anyone looks for an action.

  ## No horizontal scrolling

  The list was a five-column table that did not fit and scrolled sideways. It is
  a list now: each tool's name and status on one line, its description under it,
  and what uses it as small print. Long text truncates with the full value on
  hover rather than pushing the page wider — a page that scrolls sideways has
  hidden something from you and not said what.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.LiveView

  import Atelier.Web.Layouts

  alias Atelier.Definitions
  alias Atelier.Schema.ToolContract
  alias Atelier.Tests
  alias Atelier.Tests.Runner
  alias Atelier.Tools
  alias Atelier.Tools.Output
  alias Atelier.Tools.Scaffold
  alias Atelier.Tools.Variable
  alias Atelier.Web.Paths
  alias Atelier.Web.Tools.Show, as: ToolsShow

  @blank_output %{"type" => "string", "description" => "", "fields" => []}

  @blank_fields %{
    "name" => "",
    "description" => "",
    "side_effect_free" => false,
    "sandbox_mode" => "",
    "changelog" => ""
  }

  @impl true
  def mount(params, session, socket) do
    action = socket.assigns.live_action
    prefix = Paths.prefix(Map.fetch!(session, "atelier_path"), depth(action))

    socket =
      socket
      |> assign(
        prefix: prefix,
        page_title: title(action, params["tool_name"]),
        flash_note: nil,
        suite_result: nil,
        cases: [],
        draft_inputs: [],
        draft_output: @blank_output,
        fields: @blank_fields,
        contract: nil
      )
      |> load()

    {:ok, load_action(socket, action, params)}
  end

  # `/tools` is one segment past the mount point, `/tools/:name` two, and
  # `/tools/:name/edit` three.
  defp depth(:index), do: 1
  defp depth(:new), do: 2
  defp depth(:show), do: 2
  defp depth(:edit), do: 3

  defp title(:index, _name), do: "Tools"
  defp title(:new, _name), do: "New tool"
  defp title(:show, name), do: name
  defp title(:edit, name), do: "Edit · #{name}"

  defp load_action(socket, :new, _params) do
    assign(socket,
      contract: nil,
      draft_inputs: [],
      draft_output: @blank_output,
      fields: @blank_fields
    )
  end

  defp load_action(socket, action, %{"tool_name" => name}) when action in [:show, :edit] do
    case Tools.get(name) do
      nil ->
        assign(socket, contract: nil, missing: name)

      contract ->
        socket
        |> assign(
          contract: contract,
          cases: Tests.list_tool_cases(name),
          draft_inputs: Enum.map(ToolContract.variables(contract), &Variable.to_map/1),
          draft_output: contract.output |> Output.normalise() |> Output.to_map(),
          fields: %{
            "name" => contract.name,
            "description" => contract.description || "",
            "side_effect_free" => contract.side_effect_free,
            "sandbox_mode" =>
              (contract.sandbox_mode && Jason.encode!(contract.sandbox_mode)) || "",
            "changelog" => ""
          }
        )
    end
  end

  defp load_action(socket, _action, _params), do: socket

  defp load(socket) do
    contracts = Tools.list()

    assign(socket,
      contracts: contracts,
      users: users_by_tool(),
      awaiting: Enum.count(contracts, &(&1.status == "awaiting_implementation")),
      unfulfilled: Enum.count(contracts, &(&1.status == "contract_unfulfilled"))
    )
  end

  # Which agents name each tool. Answering "is anything using this" from the
  # catalog is what makes a contract safe to change or retire.
  defp users_by_tool do
    for agent <- Definitions.list_agents(),
        {:ok, definition, _version} <- [Definitions.active_definition(agent.key)],
        tool <- definition.tools,
        reduce: %{} do
      acc -> Map.update(acc, tool, [agent.key], &[agent.key | &1])
    end
  end

  ## Events -------------------------------------------------------------------

  @impl true
  def handle_event("reconcile", _params, socket) do
    %{ready: ready} = Tools.reconcile()

    {:noreply,
     socket
     |> load()
     |> assign(flash_note: "Rechecked against the registry; #{length(ready)} implemented.")}
  end

  def handle_event("add_input", _params, socket) do
    blank = %{
      "name" => "",
      "type" => "string",
      "description" => "",
      "required" => false,
      "default" => nil,
      "enum" => []
    }

    {:noreply, assign(socket, draft_inputs: socket.assigns.draft_inputs ++ [blank])}
  end

  def handle_event("remove_input", %{"index" => index}, socket) do
    {:noreply,
     assign(socket,
       draft_inputs: List.delete_at(socket.assigns.draft_inputs, String.to_integer(index))
     )}
  end

  def handle_event("add_output_field", _params, socket) do
    fields =
      socket.assigns.draft_output["fields"] ++
        [%{"name" => "", "type" => "string", "description" => ""}]

    {:noreply,
     assign(socket, draft_output: Map.put(socket.assigns.draft_output, "fields", fields))}
  end

  def handle_event("remove_output_field", %{"index" => index}, socket) do
    fields = List.delete_at(socket.assigns.draft_output["fields"], String.to_integer(index))

    {:noreply,
     assign(socket, draft_output: Map.put(socket.assigns.draft_output, "fields", fields))}
  end

  # The form drives the assigns rather than the other way round, so adding a row
  # does not discard what has already been typed into the others.
  def handle_event("contract_change", params, socket) do
    {:noreply,
     assign(socket,
       # Every scalar field is held here too. Without that, any re-render — adding
       # an argument, switching the result type — reset each input to what the
       # server last rendered, which for a new tool is empty. You typed a name,
       # added an argument, and the name vanished.
       fields: %{
         "name" => params["name"] || "",
         "description" => params["description"] || "",
         "side_effect_free" => params["side_effect_free"] == "on",
         "sandbox_mode" => params["sandbox_mode"] || "",
         "changelog" => params["changelog"] || ""
       },
       draft_inputs: indexed(params["inputs"], socket.assigns.draft_inputs),
       draft_output: %{
         "type" => params["output_type"] || "string",
         "description" => params["output_description"] || "",
         "fields" => indexed(params["output_fields"], socket.assigns.draft_output["fields"])
       }
     )}
  end

  def handle_event("save_contract", params, socket) do
    inputs = indexed(params["inputs"], socket.assigns.draft_inputs)

    output = %{
      "type" => params["output_type"] || "string",
      "description" => params["output_description"],
      "fields" => indexed(params["output_fields"], socket.assigns.draft_output["fields"])
    }

    # No `input_schema` field: it is derived from the arguments. The whole class
    # of "malformed JSON in a textarea" went with it.
    attrs = %{
      name: String.trim(params["name"] || ""),
      description: params["description"],
      inputs: inputs,
      output: output,
      side_effect_free: params["side_effect_free"] == "on",
      sandbox_mode: decode_sandbox(params["sandbox_mode"]),
      changelog: params["changelog"]
    }

    case Tools.upsert(attrs) do
      {:ok, contract} ->
        {:noreply,
         socket
         |> put_flash(:info, note_for(contract))
         |> push_navigate(to: Paths.tool(socket.assigns.prefix, contract.name))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, flash_note: errors(changeset))}

      {:error, reason} ->
        {:noreply, assign(socket, flash_note: reason)}
    end
  end

  def handle_event("add_case", params, socket) do
    contract = socket.assigns.contract

    with {:ok, arguments} <- decode_json(params["arguments"]) do
      case Tests.create(%{
             subject: "tool",
             tool_name: contract.name,
             name: String.trim(params["name"] || ""),
             arguments: arguments,
             assertions: assertions_for(params["expect"]),
             origin: "ui"
           }) do
        {:ok, _case} ->
          {:noreply,
           assign(socket, cases: Tests.list_tool_cases(contract.name), flash_note: "Case added.")}

        {:error, changeset} ->
          {:noreply, assign(socket, flash_note: errors(changeset))}
      end
    else
      {:error, reason} -> {:noreply, assign(socket, flash_note: reason)}
    end
  end

  def handle_event("run_cases", _params, socket) do
    {:ok, test_run} = Runner.run_tool_suite()

    {:noreply,
     assign(socket,
       suite_result: test_run,
       flash_note: "#{test_run.passed}/#{test_run.total} tool cases passed."
     )}
  end

  ## Helpers ------------------------------------------------------------------

  # Three shapes cover almost every tool case worth writing, and each maps to
  # assertions somebody could have written by hand. Offering the JSON directly
  # would be more general and would mean nobody writes one.
  defp assertions_for("rejects"),
    do: [%{"tier" => "tool_schema", "kind" => "rejects", "config" => %{}}]

  defp assertions_for("runs"),
    do: [
      %{"tier" => "tool_schema", "kind" => "accepts", "config" => %{}},
      %{"tier" => "tool_result", "kind" => "ok", "config" => %{}}
    ]

  defp assertions_for(_accepts),
    do: [%{"tier" => "tool_schema", "kind" => "accepts", "config" => %{}}]

  defp decode_json(nil), do: {:ok, %{}}
  defp decode_json(""), do: {:ok, %{}}

  defp decode_json(raw) do
    case Jason.decode(raw) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      {:ok, _other} -> {:error, "that has to be a JSON object"}
      # The parser's own message names the character and position, which is more
      # use than "invalid JSON".
      {:error, error} -> {:error, "could not read the JSON: " <> Exception.message(error)}
    end
  end

  defp decode_sandbox(raw) do
    case decode_json(raw) do
      {:ok, decoded} when decoded == %{} -> nil
      {:ok, decoded} -> decoded
      {:error, _reason} -> nil
    end
  end

  # Form rows arrive as %{"0" => %{...}} and lose their order; the index is what
  # the author sees, so it is restored rather than left to map ordering. Falls
  # back to what is already in state, so a row added mid-edit does not blank the
  # rest of the form on its way back.
  defp indexed(nil, fallback), do: fallback

  defp indexed(rows, _fallback) when is_map(rows) do
    rows
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, row} -> row end)
    |> Enum.reject(&(String.trim(&1["name"] || "") == ""))
  end

  defp indexed(_rows, fallback), do: fallback

  # Only for a tool something implements. An unimplemented one has no code to
  # disagree with the contract, and saying "the code does not match" about code
  # that does not exist sends the reader looking for a bug instead of writing the
  # tool. The status pill already says what is actually missing.
  defp fulfilment_problems(contract) do
    if Tools.implemented?(contract.name) do
      case Tools.fulfilment(contract) do
        :ok -> []
        {:error, problems} -> problems
      end
    else
      []
    end
  end

  defp note_for(%{status: "awaiting_implementation", name: name}),
    do: "Saved #{name}. Nothing implements it yet, so no agent naming it can be published."

  defp note_for(%{status: "contract_unfulfilled", name: name}),
    do: "Saved #{name}. The code here does not match it, so no agent naming it can be published."

  defp note_for(%{name: name}), do: "Saved #{name}."

  defp errors(changeset) do
    changeset.errors
    |> Enum.map(fn {field, {message, _}} -> "#{field} #{message}" end)
    |> Enum.join("; ")
  end

  defp expectation(%{assertions: assertions}) do
    kinds = Enum.map(assertions, & &1["kind"])

    cond do
      "rejects" in kinds -> "expects rejection"
      "ok" in kinds -> "expects it to run"
      true -> "expects acceptance"
    end
  end

  defp tool_case_name(_test_run, id) do
    case Tests.get(id) do
      nil -> id
      test_case -> test_case.name
    end
  end

  defp status_class("ready"), do: "ok"
  defp status_class("retired"), do: "mute"
  defp status_class("contract_unfulfilled"), do: "err"
  defp status_class(_), do: "warn"

  defp status_label("awaiting_implementation"), do: "no implementation"
  defp status_label("contract_unfulfilled"), do: "code does not match"
  defp status_label(status), do: String.replace(status, "_", " ")

  defp inspect_module(nil), do: "—"
  defp inspect_module(module), do: inspect(module)

  ## Render -------------------------------------------------------------------

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <.shell
      title="Tools"
      subtitle="What the model is offered, and what backs it."
      prefix={@prefix}
      active={:tools}
    >
      <:actions>
        <a class="ab-button ab-primary" href={Paths.new_tool(@prefix)}>New tool</a>
        <button phx-click="reconcile">Recheck the registry</button>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={@awaiting > 0 or @unfulfilled > 0} class="ab-card">
        <p :if={@awaiting > 0}>
          <span class="ab-pill warn">{@awaiting} awaiting implementation</span>
          Contract-first authoring is fine; publishing an agent that names one is not.
        </p>
        <p :if={@unfulfilled > 0}>
          <span class="ab-pill err">{@unfulfilled} the code does not match</span>
          Worse than unimplemented — the model would be told one thing and the code
          would do another.
        </p>
      </div>

      <div :if={@contracts == []} class="ab-card">
        <p class="ab-empty">
          No tool contracts yet. A contract is the model-facing half of a tool — its
          name, what it takes, and what it gives back. The Elixir behind it stays in
          the application, reviewed as code.
        </p>
      </div>

      <ul :if={@contracts != []} class="ab-items ab-divided ab-card">
        <li :for={contract <- @contracts}>
          <span class="ab-item-head">
            <a class="ab-mono ab-tool-name" href={Paths.tool(@prefix, contract.name)}>
              {contract.name}
            </a>
            <span class={"ab-pill #{status_class(contract.status)}"}>
              {status_label(contract.status)}
            </span>
            <span :if={contract.side_effect_free} class="ab-pill ok">read-only</span>
            <span :if={!contract.side_effect_free && Tools.invocable?(contract)} class="ab-pill warn">
              sandboxed
            </span>
            <span :if={!contract.side_effect_free && !Tools.invocable?(contract)} class="ab-pill err">
              never invoked
            </span>
          </span>

          <span class="ab-desc ab-clamp" title={contract.description}>{contract.description}</span>

          <span class="ab-desc ab-mono ab-truncate" title={used_by_text(@users, contract.name)}>
            {used_by_text(@users, contract.name)}
          </span>
        </li>
      </ul>
    </.shell>
    """
  end

  def render(%{live_action: :show, contract: nil} = assigns) do
    ~H"""
    <.shell title="Tools" prefix={@prefix} active={:tools}>
      <div class="ab-card">
        <p class="ab-empty">No contract by that name.</p>
        <p><a href={Paths.tools(@prefix)}>Back to the catalog &rarr;</a></p>
      </div>
    </.shell>
    """
  end

  def render(%{live_action: :show} = assigns) do
    ~H"""
    <.shell title={@contract.name} prefix={@prefix} active={:tools}>
      <:breadcrumb>
        <a href={Paths.tools(@prefix)}>Tools</a> / {@contract.name}
      </:breadcrumb>

      <:actions>
        <span class="ab-mono ab-held">v{@contract.version}</span>
        <a class="ab-button ab-primary" href={Paths.edit_tool(@prefix, @contract.name)}>
          Edit contract
        </a>
      </:actions>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div :if={fulfilment_problems(@contract) != []} class="ab-card">
        <h2>The code does not match this contract</h2>
        <p>
          An agent naming this tool cannot be published. The model would be told one
          thing and the implementation would do another, which is worse than an
          unimplemented tool: nothing about the catalog looks wrong.
        </p>
        <ul class="ab-items">
          <li :for={problem <- fulfilment_problems(@contract)}>{problem}</li>
        </ul>
      </div>

      <div class="ab-card">
        <h2>Contract</h2>
        <dl class="ab-kv">
          <dt>Status</dt>
          <dd>
            <span class={"ab-pill #{status_class(@contract.status)}"}>
              {status_label(@contract.status)}
            </span>
          </dd>
          <dt>Effects</dt>
          <dd>
            <span :if={@contract.side_effect_free} class="ab-pill ok">read-only</span>
            <span :if={!@contract.side_effect_free && Tools.invocable?(@contract)} class="ab-pill warn">
              sandboxed
            </span>
            <span :if={!@contract.side_effect_free && !Tools.invocable?(@contract)} class="ab-pill err">
              never invoked
            </span>
          </dd>
          <dt>Implementation</dt>
          <dd class="ab-mono ab-truncate" title={inspect_module(Tools.implementation(@contract.name))}>
            {inspect_module(Tools.implementation(@contract.name))}
          </dd>
          <dt>Used by</dt>
          <dd class="ab-mono">{used_by(@users, @contract.name)}</dd>
        </dl>

        <p>{@contract.description}</p>
      </div>

      <div class="ab-card">
        <h2>Takes and returns</h2>
        <ToolsShow.contract contract={@contract} heading={false} />
      </div>

      <div class="ab-card">
        <h2>Cases</h2>
        <p class="ab-desc">
          A tool case exercises this tool on its own — no agent, no model, no prompt.
          The schema check runs for every tool including ones that must never be
          executed; running the implementation needs
          <span class="ab-mono">side_effect_free</span> or a declared sandbox.
        </p>

        <ul :if={@cases != []} class="ab-items">
          <li :for={test_case <- @cases}>
            <span class="ab-item-head">
              <strong>{test_case.name}</strong>
              <span class="ab-pill mute">{expectation(test_case)}</span>
              <span :if={test_case.required} class="ab-pill err">required</span>
            </span>
            <span class="ab-desc ab-mono ab-truncate" title={Jason.encode!(test_case.arguments || %{})}>
              {Jason.encode!(test_case.arguments || %{})}
            </span>
          </li>
        </ul>

        <form phx-submit="add_case" class="ab-row">
          <input name="name" placeholder="Case name" required />
          <input name="arguments" placeholder={~s({"path": "/tmp/x"})} />
          <select name="expect">
            <option value="accepts">the contract accepts these arguments</option>
            <option value="rejects">the contract rejects these arguments</option>
            <option value="runs">it accepts them and the tool runs</option>
          </select>
          <button type="submit" class="ab-primary">Add case</button>
        </form>

        <button :if={@cases != []} phx-click="run_cases" style="margin-top:.9rem">
          Run every tool case
        </button>
      </div>

      <div :if={@suite_result} class="ab-card">
        <h2>Case results</h2>
        <ul class="ab-items">
          <li :for={result <- @suite_result.results}>
            <span class="ab-item-head">
              <strong>{tool_case_name(@suite_result, result.test_case_id)}</strong>
              <span class={"ab-pill #{if result.outcome == "pass", do: "ok", else: "err"}"}>
                {result.outcome}
              </span>
            </span>
            <span :for={assertion <- result.assertion_results} class="ab-desc">
              <span class="ab-mono">{assertion["tier"]}/{assertion["kind"]}</span>
              — {assertion["detail"]}
            </span>
          </li>
        </ul>
      </div>

      <div :if={@contract.status == "awaiting_implementation"} class="ab-card">
        <h2>Implementation stub</h2>
        <p>
          Nothing implements this yet. Copy this into the application, register it, and
          the catalog will pick it up on the next recheck.
        </p>
        <pre>{Scaffold.implementation(@contract)}</pre>
        <pre>{Scaffold.registration(@contract)}</pre>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell title={if @contract, do: "Edit · #{@contract.name}", else: "New tool"} prefix={@prefix} active={:tools}>
      <:breadcrumb>
        <a href={Paths.tools(@prefix)}>Tools</a> /
        <span :if={@contract}>{@contract.name} / edit</span>
        <span :if={is_nil(@contract)}>new</span>
      </:breadcrumb>

      <div :if={@flash_note} class="ab-card"><strong>{@flash_note}</strong></div>

      <div class="ab-card">
        <p class="ab-desc">
          A contract is the model-facing half of a tool: its name, what it claims to
          do, the arguments it takes, and what it gives back. The Elixir behind it
          stays in the application and is reviewed as code.
          <br />This form cannot write behaviour, only describe it.
        </p>
        <p :if={@contract} class="ab-desc">
          Saving writes a new version rather than changing this one, because an agent
          version that referenced the old shape is entitled to still mean what it meant.
        </p>
      </div>

      <form phx-change="contract_change" phx-submit="save_contract">
        <div class="ab-card">
          <h2>Identity</h2>
          <dl class="ab-kv">
            <dt>Name</dt>
            <dd>
              <input
                name="name"
                value={@fields["name"]}
                readonly={not is_nil(@contract)}
                placeholder="run_infracost"
                required
              />
              <div class="ab-desc">
                Lowercase with underscores — the model sees this.
                {if @contract, do: "A tool cannot be renamed; author a new one instead."}
              </div>
            </dd>

            <dt>Description</dt>
            <dd>
              <textarea name="description" rows="3" placeholder="What it does, and when the model should reach for it.">{@fields["description"]}</textarea>
            </dd>

            <dt>Effects</dt>
            <dd>
              <label class="ab-check">
                <input type="checkbox" name="side_effect_free" checked={@fields["side_effect_free"]} />
                read-only — safe to invoke
              </label>
              <div class="ab-desc">
                Leave this off for anything that writes, deploys, or spends. A tool with
                effects is never invoked from here unless it also declares how it can be
                run safely.
              </div>
            </dd>

            <dt>Sandbox</dt>
            <dd>
              <textarea name="sandbox_mode" rows="2" placeholder={~s({"kind": "temp_dir"} — how this tool may be run safely, if it can be)}>{@fields["sandbox_mode"]}</textarea>
            </dd>

            <dt>Changelog</dt>
            <dd><input name="changelog" value={@fields["changelog"]} placeholder="Why this version" /></dd>
          </dl>
        </div>

        <div class="ab-card">
          <h2>Arguments</h2>
          <p class="ab-desc">
            What the model may send. The input schema it is shown is derived from this,
            so there is one thing to keep right rather than two.
          </p>

          <p :if={@draft_inputs == []} class="ab-empty">
            No arguments. A tool that takes none is fine — say so by leaving this empty.
          </p>

          <div :for={{input, index} <- Enum.with_index(@draft_inputs)} class="ab-var">
            <div class="ab-item-head">
              <input name={"inputs[#{index}][name]"} value={input["name"]} placeholder="name" required />
              <select name={"inputs[#{index}][type]"}>
                <option
                  :for={type <- Variable.types()}
                  value={type}
                  selected={to_string(input["type"]) == to_string(type)}
                >
                  {type}
                </option>
              </select>
              <label class="ab-check">
                <input type="hidden" name={"inputs[#{index}][required]"} value="false" />
                <input
                  type="checkbox"
                  name={"inputs[#{index}][required]"}
                  value="true"
                  checked={input["required"] in [true, "true"]}
                /> required
              </label>
              <button type="button" phx-click="remove_input" phx-value-index={index} class="ab-danger">
                Remove
              </button>
            </div>
            <input
              name={"inputs[#{index}][description]"}
              value={input["description"]}
              placeholder="what it is used for"
            />
          </div>

          <button type="button" phx-click="add_input">Add an argument</button>
        </div>

        <div class="ab-card">
          <h2>Result</h2>
          <p class="ab-desc">
            What the model gets back. Declaring it is what lets an implementation be
            checked against this contract rather than trusted to match it.
          </p>

          <dl class="ab-kv">
            <dt>Type</dt>
            <dd>
              <select name="output_type">
                <option
                  :for={type <- Output.types()}
                  value={type}
                  selected={to_string(@draft_output["type"]) == to_string(type)}
                >
                  {type}
                </option>
              </select>
            </dd>
            <dt>Description</dt>
            <dd>
              <textarea name="output_description" rows="2" placeholder="What comes back, and what the model can do with it">{@draft_output["description"]}</textarea>
            </dd>
          </dl>

          <div :if={@draft_output["type"] == "object"}>
            <p class="ab-desc">Fields the result is promised to carry.</p>

            <div :for={{field, index} <- Enum.with_index(@draft_output["fields"])} class="ab-var">
              <div class="ab-item-head">
                <input name={"output_fields[#{index}][name]"} value={field["name"]} placeholder="name" />
                <select name={"output_fields[#{index}][type]"}>
                  <option
                    :for={type <- Variable.types()}
                    value={type}
                    selected={to_string(field["type"]) == to_string(type)}
                  >
                    {type}
                  </option>
                </select>
                <button
                  type="button"
                  phx-click="remove_output_field"
                  phx-value-index={index}
                  class="ab-danger"
                >
                  Remove
                </button>
              </div>
              <input
                name={"output_fields[#{index}][description]"}
                value={field["description"]}
                placeholder="what it is"
              />
            </div>

            <button type="button" phx-click="add_output_field">Add a field</button>
          </div>
        </div>

        <div class="ab-row">
          <button type="submit" class="ab-primary">
            {if @contract, do: "Save a new version", else: "Create the tool"}
          </button>
          <a href={if @contract, do: Paths.tool(@prefix, @contract.name), else: Paths.tools(@prefix)}>
            Cancel
          </a>
        </div>
      </form>
    </.shell>
    """
  end

  # The list needs the words, because the value stands alone in a row of pills.
  # The detail page has a "Used by" label already, and repeating it reads as a
  # stutter.
  defp used_by_text(users, name), do: "used by " <> used_by(users, name)

  defp used_by(users, name) do
    case Map.get(users, name, []) do
      [] -> "nothing"
      agents -> agents |> Enum.sort() |> Enum.join(", ")
    end
  end
end

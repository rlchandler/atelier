defmodule Atelier.Web.Testing.FixtureForm do
  @moduledoc """
  The fixture form: its state, its rendering, and what it saves.

  An agent or chain fixture is a conversation plus context values and, when
  a middleware needs it, starting state; a tool fixture is the arguments a
  tool is called with. Every part is a form — the conversation through
  `Atelier.Web.Testing.Messages`, one field per declared context variable,
  todos and metadata as rows, one field per declared tool argument. The one
  JSON box left is for a tool argument the contract does not declare, which
  is a deliberate way to write a case about a bad call and has no fields to
  be generated from.

  Both kinds are the same module because both are "a saved input for a
  subject", and the screens that list, run, and delete them do not care which.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Schema.Fixture
  alias Atelier.Schema.ToolContract
  alias Atelier.Web.Paths
  alias Atelier.Web.Testing.Messages
  alias Atelier.Web.Tools.Show, as: ToolsShow

  @todo_statuses ~w(pending in_progress completed cancelled)

  @type form :: %{String.t() => term()}

  @doc "An empty form."
  @spec blank() :: form()
  def blank do
    %{
      "name" => "",
      "description" => "",
      "messages" => Messages.blank(),
      "context" => %{},
      "todos" => [],
      "metadata" => [],
      "arguments" => %{},
      "arguments_json" => ""
    }
  end

  @doc "The form for an existing fixture."
  @spec from_fixture(Fixture.t()) :: form()
  def from_fixture(%Fixture{input: input} = fixture) do
    arguments = input["arguments"] || %{}

    %{
      "name" => fixture.name || "",
      "description" => fixture.description || "",
      "messages" => Messages.from_input(input["messages"]),
      "context" => input["context"] || %{},
      "todos" => todo_rows(input["todos"]),
      "metadata" => metadata_rows(input["metadata"]),
      "arguments" => Map.new(arguments, fn {k, v} -> {k, scalar_to_string(v)} end),
      "arguments_json" =>
        if(arguments == %{}, do: "", else: Jason.encode!(arguments, pretty: true))
    }
  end

  @doc """
  A form pre-filled from a captured turn's request — the messages that were sent
  and any context — so the turn can be reviewed and edited before it is saved,
  rather than saved silently. `interaction` is the host's serialized request, the
  same shape `Atelier.Fixtures.from_interaction/2` reads.
  """
  @spec from_interaction(map(), keyword()) :: form()
  def from_interaction(interaction, opts \\ []) when is_map(interaction) do
    %{
      blank()
      | "name" => Keyword.get(opts, :name, ""),
        "description" => Keyword.get(opts, :description, ""),
        "messages" => Messages.from_input(interaction["messages"]),
        "context" => interaction["context"] || %{}
    }
  end

  defp todo_rows(todos) when is_list(todos) do
    Enum.map(todos, fn
      %{} = todo -> %{"content" => todo["content"] || "", "status" => todo["status"] || "pending"}
      text when is_binary(text) -> %{"content" => text, "status" => "pending"}
      _ -> %{"content" => "", "status" => "pending"}
    end)
  end

  defp todo_rows(_), do: []

  defp metadata_rows(%{} = metadata) do
    Enum.map(metadata, fn {key, value} ->
      %{"key" => to_string(key), "value" => scalar_to_string(value)}
    end)
  end

  defp metadata_rows(_), do: []

  defp scalar_to_string(value) when is_binary(value), do: value
  defp scalar_to_string(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp scalar_to_string(value), do: Jason.encode!(value)

  @doc "The statuses a todo can be in."
  @spec todo_statuses() :: [String.t()]
  def todo_statuses, do: @todo_statuses

  @doc "Fold a `phx-change` into the form."
  @spec apply_params(form(), map()) :: form()
  def apply_params(form, params) do
    form
    |> Map.put("name", params["name"] || form["name"])
    |> Map.put("description", params["description"] || form["description"])
    |> Map.put("messages", Messages.from_params(params["messages"], form["messages"]))
    |> Map.put("context", params["context"] || form["context"])
    |> Map.put("todos", rows_from(params["todos"], form["todos"], ~w(content status)))
    |> Map.put("metadata", rows_from(params["metadata"], form["metadata"], ~w(key value)))
    |> Map.put("arguments", params["arguments"] || form["arguments"])
    |> Map.put("arguments_json", params["arguments_json"] || form["arguments_json"])
  end

  # Row params arrive as %{"0" => %{...}}; the index order is the author's.
  defp rows_from(%{} = params, _current, keys) do
    params
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, row} -> Map.new(keys, &{&1, row[&1] || ""}) end)
  end

  defp rows_from(_params, current, _keys), do: current || []

  @doc """
  One of the form's own events: the conversation's (`msg_*`), a todo row's
  (`todo_add`, `todo_remove`), a metadata row's (`meta_add`, `meta_remove`).
  """
  @spec update(form(), String.t(), map(), [Messages.tool()]) :: form()
  def update(form, "msg_" <> _ = event, params, tools),
    do: Map.put(form, "messages", Messages.update(form["messages"], event, params, tools))

  def update(form, "todo_add", _params, _tools),
    do: Map.update(form, "todos", [], &(&1 ++ [%{"content" => "", "status" => "pending"}]))

  def update(form, "todo_remove", %{"index" => index}, _tools),
    do: Map.update(form, "todos", [], &List.delete_at(&1, String.to_integer(index)))

  def update(form, "meta_add", _params, _tools),
    do: Map.update(form, "metadata", [], &(&1 ++ [%{"key" => "", "value" => ""}]))

  def update(form, "meta_remove", %{"index" => index}, _tools),
    do: Map.update(form, "metadata", [], &List.delete_at(&1, String.to_integer(index)))

  def update(form, _event, _params, _tools), do: form

  @doc """
  The attributes to save, for a subject of `kind`.

  Messages, context, and state for an agent or a chain; `tools` names the
  tools the agent offers so a tool call's arguments are cast by their
  contracts. Arguments for a tool, typed by the contract's declared
  variables, with the raw JSON box winning when it is present.
  """
  @spec to_attrs(form(), :agent | :tool | :chain, ToolContract.t() | nil, [Messages.tool()]) ::
          {:ok, map()} | {:error, String.t()}
  def to_attrs(form, kind, contract, tools \\ [])

  def to_attrs(form, :tool, contract, _tools) do
    with {:ok, arguments} <- arguments_from(form, contract) do
      {:ok,
       %{
         "name" => String.trim(form["name"] || ""),
         "description" => blank_to_nil(form["description"]),
         "source" => "manual",
         "input" => %{"arguments" => arguments}
       }}
    end
  end

  def to_attrs(form, _kind, _contract, tools) do
    context =
      (form["context"] || %{})
      |> Enum.reject(fn {_name, value} -> value in [nil, ""] end)
      |> Map.new()

    input =
      %{"messages" => Messages.to_input(form["messages"] || [], tools), "context" => context}
      |> put_todos(form["todos"])
      |> put_metadata(form["metadata"])

    {:ok,
     %{
       "name" => String.trim(form["name"] || ""),
       "description" => blank_to_nil(form["description"]),
       "source" => "manual",
       "input" => input
     }}
  end

  # `todos` and `metadata` matter once real middleware runs: TodoList reads the
  # first, and an agent whose behaviour depends on metadata a middleware wrote
  # cannot be reproduced without the second. Blank rows are left out, and an
  # empty list is left off the input altogether.
  defp put_todos(input, rows) do
    todos =
      rows
      |> List.wrap()
      |> Enum.reject(&(String.trim(&1["content"] || "") == ""))
      |> Enum.map(&%{"content" => String.trim(&1["content"]), "status" => status(&1["status"])})

    if todos == [], do: input, else: Map.put(input, "todos", todos)
  end

  defp status(status) when status in @todo_statuses, do: status
  defp status(_), do: "pending"

  defp put_metadata(input, rows) do
    metadata =
      rows
      |> List.wrap()
      |> Enum.reject(&(String.trim(&1["key"] || "") == ""))
      |> Map.new(&{String.trim(&1["key"]), Messages.cast_argument(&1["value"] || "", nil)})

    if metadata == %{}, do: input, else: Map.put(input, "metadata", metadata)
  end

  defp arguments_from(form, contract) do
    case String.trim(form["arguments_json"] || "") do
      "" ->
        {:ok, typed_arguments(form["arguments"] || %{}, contract)}

      raw ->
        case Jason.decode(raw) do
          {:ok, %{} = map} -> {:ok, map}
          {:ok, _} -> {:error, "arguments must be a JSON object"}
          {:error, _} -> {:error, "arguments are not valid JSON"}
        end
    end
  end

  # One field per declared variable, cast by its declared type so a number
  # arrives as a number. Blank fields are omitted, which is how an optional
  # argument is left out.
  defp typed_arguments(fields, contract) do
    types =
      case contract do
        nil -> %{}
        contract -> Map.new(ToolContract.variables(contract), &{&1.name, to_string(&1.type)})
      end

    fields
    |> Enum.reject(fn {_name, value} -> value in [nil, ""] end)
    |> Map.new(fn {name, value} ->
      {name, Messages.cast_argument(value, Map.get(types, name))}
    end)
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)

  @doc "The changeset's own words, not a generic \"invalid\"."
  @spec errors(Ecto.Changeset.t()) :: String.t()
  def errors(changeset) do
    changeset.errors
    |> Enum.map(fn {field, {message, _}} -> "#{field} #{message}" end)
    |> Enum.join("; ")
  end

  @doc "What the conversation editor offers for tool calls: the agent's tools, from the catalog."
  @spec tools(map() | nil, [ToolContract.t()]) :: [Messages.tool()]
  def tools(%{tools: names}, catalog), do: Messages.tools_for(names, catalog)
  def tools(_definition, _catalog), do: []

  ## Rendering ------------------------------------------------------------------

  attr(:form, :map, required: true)
  attr(:kind, :atom, required: true)

  attr(:definition, :any,
    default: nil,
    doc: "the agent definition, for its context variables and tools"
  )

  attr(:contract, :any, default: nil, doc: "the tool contract, for its declared variables")
  attr(:catalog, :list, default: [])
  attr(:prefix, :string, required: true)
  attr(:cancel_href, :string, required: true)
  attr(:editing?, :boolean, default: false)

  def fixture_form(assigns) do
    assigns = assign(assigns, :tools, tools(assigns.definition, assigns.catalog))

    ~H"""
    <form phx-change="fixture_change" phx-submit="fixture_save">
      <div class="ab-card">
        <label class="ab-field">
          <span>Name</span>
          <input name="name" value={@form["name"]} placeholder="What this input is" required />
        </label>
        <label class="ab-field">
          <span>Description</span>
          <textarea name="description" rows="5" placeholder="Why it exists, for the next person">{@form["description"]}</textarea>
        </label>
      </div>

      <%= if @kind == :tool do %>
        <.arguments_fields form={@form} contract={@contract} />
      <% else %>
        <div class="ab-card">
          <h2>Messages</h2>
          <p class="ab-desc">
            The conversation this is run against — more than one turn, when what you
            are testing only shows up after a few. An assistant turn can call tools,
            and a tool turn answers them, so a conversation captured from a trace is
            edited whole.
          </p>
          <Messages.rows rows={@form["messages"]} tools={@tools} />
        </div>
        <.context_fields form={@form} definition={@definition} />
        <.state_fields form={@form} />
        <.tools_card definition={@definition} catalog={@catalog} prefix={@prefix} />
      <% end %>

      <div class="ab-row">
        <button type="submit" class="ab-primary">{if @editing?, do: "Save Changes", else: "Save Fixture"}</button>
        <a href={@cancel_href} class="ab-button">Cancel</a>
      </div>
    </form>
    """
  end

  defp context_fields(assigns) do
    variables = (assigns.definition && assigns.definition.context_variables) || []
    assigns = assign(assigns, :variables, variables)

    ~H"""
    <div class="ab-card">
      <h2>Context</h2>
      <p :if={@variables == []} class="ab-empty">
        {if @definition, do: "This agent declares no context variables.", else: "No context variables to fill."}
      </p>

      <dl :if={@variables != []} class="ab-kv">
        <%= for variable <- @variables do %>
          <dt>
            <span class="ab-mono">{variable.name}</span>
            <span :if={variable.required} class="ab-pill warn">required</span>
          </dt>
          <dd>
            <input
              name={"context[#{variable.name}]"}
              value={Map.get(@form["context"], variable.name) || variable.default}
              required={variable.required and is_nil(variable.default)}
            />
            <div :if={variable.description || variable.source} class="ab-desc">
              {variable.description}
              <span :if={variable.source} class="ab-mono">· from {variable.source}</span>
            </div>
          </dd>
        <% end %>
      </dl>
    </div>
    """
  end

  defp state_fields(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>State</h2>
      <p class="ab-desc">
        What the agent is treated as already carrying. Most fixtures need none of
        this; it matters when a middleware reads it — TodoList reads todos, and
        an agent whose behaviour turns on metadata another middleware wrote
        cannot be reproduced without it.
      </p>

      <h2>Todos</h2>
      <div :for={{todo, index} <- Enum.with_index(@form["todos"])} class="ab-row" id={"todo-#{index}"}>
        <input name={"todos[#{index}][content]"} value={todo["content"]} placeholder="What is to be done" />
        <select name={"todos[#{index}][status]"}>
          <option :for={status <- todo_statuses()} value={status} selected={todo["status"] == status}>{status}</option>
        </select>
        <button type="button" phx-click="todo_remove" phx-value-index={index} class="ab-danger">Remove</button>
      </div>
      <button type="button" phx-click="todo_add">Add a Todo</button>

      <h2 style="margin-top:1rem">Metadata</h2>
      <p class="ab-desc">A value that parses as JSON is kept as that value; anything else is text.</p>
      <div :for={{entry, index} <- Enum.with_index(@form["metadata"])} class="ab-row" id={"meta-#{index}"}>
        <input name={"metadata[#{index}][key]"} value={entry["key"]} placeholder="key" class="ab-mono" />
        <input name={"metadata[#{index}][value]"} value={entry["value"]} placeholder="value" />
        <button type="button" phx-click="meta_remove" phx-value-index={index} class="ab-danger">Remove</button>
      </div>
      <button type="button" phx-click="meta_add">Add Metadata</button>
    </div>
    """
  end

  defp tools_card(assigns) do
    tools = (assigns.definition && assigns.definition.tools) || []
    by_name = Map.new(assigns.catalog, &{&1.name, &1})

    assigns =
      assigns
      |> assign(:tools, tools)
      |> assign(:selected, tools |> Enum.map(&Map.get(by_name, &1)) |> Enum.reject(&is_nil/1))
      |> assign(:uncatalogued, tools -- Map.keys(by_name))

    ~H"""
    <div :if={@definition} class="ab-card">
      <h2>Tools</h2>
      <p :if={@tools == []} class="ab-empty">This agent offers no tools.</p>

      <div :for={tool <- @selected}>
        <ToolsShow.contract contract={tool} href={Paths.tool(@prefix, tool.name)} />
      </div>

      <p :if={@uncatalogued != []} class="ab-empty">
        Named but not in the catalog: <span class="ab-mono">{Enum.join(@uncatalogued, ", ")}</span>
      </p>
    </div>
    """
  end

  defp arguments_fields(assigns) do
    variables = (assigns.contract && ToolContract.variables(assigns.contract)) || []
    assigns = assign(assigns, :variables, variables)

    ~H"""
    <div class="ab-card">
      <h2>Arguments</h2>
      <p class="ab-desc">
        What the tool is called with — one field per argument the contract
        declares. A blank field leaves that argument out, which is how a case
        about a missing argument is written.
      </p>

      <p :if={@variables == []} class="ab-empty">The contract declares no arguments.</p>

      <dl :if={@variables != []} class="ab-kv">
        <%= for variable <- @variables do %>
          <dt>
            <span class="ab-mono">{variable.name}</span>
            <span class="ab-pill mute">{variable.type}</span>
            <span :if={variable.required} class="ab-pill warn">required</span>
          </dt>
          <dd>
            <input name={"arguments[#{variable.name}]"} value={Map.get(@form["arguments"], variable.name)} />
            <div :if={variable.description} class="ab-desc">{variable.description}</div>
          </dd>
        <% end %>
      </dl>

      <h2>Or as JSON</h2>
      <p class="ab-desc">
        The one place a fixture is written as JSON, on purpose: an argument the
        contract does not declare has no field to be generated from, and a case
        about a bad call needs exactly that. Wins over the fields when present.
      </p>
      <textarea name="arguments_json" rows="3" placeholder={~s({"path": "/tmp/x"})}>{@form["arguments_json"]}</textarea>
    </div>
    """
  end
end

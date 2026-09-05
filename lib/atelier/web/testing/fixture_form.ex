defmodule Atelier.Web.Testing.FixtureForm do
  @moduledoc """
  The fixture form: its state, its rendering, and what it saves.

  An agent or chain fixture is a conversation plus context values; a tool
  fixture is the arguments a tool is called with, one field per variable the
  contract declares. Both are the same form module because both are "a saved
  input for a subject", and the screens that list, run, and delete them do not
  care which.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Schema.Fixture
  alias Atelier.Schema.ToolContract
  alias Atelier.Web.Paths
  alias Atelier.Web.Tools.Show, as: ToolsShow

  @blank_messages [%{"role" => "user", "content" => ""}]

  @type form :: %{String.t() => term()}

  @doc "An empty form."
  @spec blank() :: form()
  def blank do
    %{
      "name" => "",
      "description" => "",
      "messages" => @blank_messages,
      "context" => %{},
      "todos" => "",
      "metadata" => "",
      "arguments" => %{},
      "arguments_json" => ""
    }
  end

  @doc "The form for an existing fixture."
  @spec from_fixture(Fixture.t()) :: form()
  def from_fixture(%Fixture{input: input} = fixture) do
    messages = input["messages"] || []
    arguments = input["arguments"] || %{}

    %{
      "name" => fixture.name || "",
      "description" => fixture.description || "",
      "messages" => if(messages == [], do: @blank_messages, else: messages),
      "context" => input["context"] || %{},
      "todos" => encode_or_blank(input["todos"]),
      "metadata" => encode_or_blank(input["metadata"]),
      "arguments" => Map.new(arguments, fn {k, v} -> {k, scalar_to_string(v)} end),
      "arguments_json" =>
        if(arguments == %{}, do: "", else: Jason.encode!(arguments, pretty: true))
    }
  end

  defp encode_or_blank(nil), do: ""
  defp encode_or_blank(value), do: Jason.encode!(value)

  defp scalar_to_string(value) when is_binary(value), do: value
  defp scalar_to_string(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp scalar_to_string(value), do: Jason.encode!(value)

  @doc "Fold a `phx-change` into the form."
  @spec apply_params(form(), map()) :: form()
  def apply_params(form, params) do
    form
    |> Map.put("name", params["name"] || form["name"])
    |> Map.put("description", params["description"] || form["description"])
    |> Map.put("messages", messages_from(params, form["messages"]))
    |> Map.put("context", params["context"] || form["context"])
    |> Map.put("todos", params["todos"] || form["todos"])
    |> Map.put("metadata", params["metadata"] || form["metadata"])
    |> Map.put("arguments", params["arguments"] || form["arguments"])
    |> Map.put("arguments_json", params["arguments_json"] || form["arguments_json"])
  end

  # Form params arrive as %{"0" => %{...}}; the index order is what the author
  # sees, so it is restored rather than trusted to map ordering.
  defp messages_from(%{"messages" => messages}, _current) when is_map(messages) do
    messages
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, message} ->
      %{"role" => message["role"] || "user", "content" => message["content"] || ""}
    end)
  end

  defp messages_from(_params, current), do: current || @blank_messages

  @doc "One more message."
  @spec add_message(form()) :: form()
  def add_message(form),
    do:
      Map.update(
        form,
        "messages",
        @blank_messages,
        &(&1 ++ [%{"role" => "user", "content" => ""}])
      )

  @doc "Drop the message at `index`, keeping at least one."
  @spec remove_message(form(), integer()) :: form()
  def remove_message(form, index) do
    messages = List.delete_at(form["messages"] || [], index)
    Map.put(form, "messages", if(messages == [], do: @blank_messages, else: messages))
  end

  @doc """
  The attributes to save, for a subject of `kind`.

  Messages and context for an agent or a chain. Tools are not a fixture's
  business: the agent's own selection decides those. Arguments for a tool,
  typed by the contract's declared variables, with a raw JSON fallback that
  wins when it is present.
  """
  @spec to_attrs(form(), :agent | :tool | :chain, ToolContract.t() | nil) ::
          {:ok, map()} | {:error, String.t()}
  def to_attrs(form, :tool, contract) do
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

  def to_attrs(form, _kind, _contract) do
    messages =
      (form["messages"] || [])
      |> Enum.reject(&(String.trim(&1["content"] || "") == ""))

    context =
      (form["context"] || %{})
      |> Enum.reject(fn {_name, value} -> value in [nil, ""] end)
      |> Map.new()

    input =
      %{"messages" => messages, "context" => context}
      |> put_state("todos", form["todos"])
      |> put_state("metadata", form["metadata"])

    {:ok,
     %{
       "name" => String.trim(form["name"] || ""),
       "description" => blank_to_nil(form["description"]),
       "source" => "manual",
       "input" => input
     }}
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
    |> Map.new(fn {name, value} -> {name, cast(value, Map.get(types, name))} end)
  end

  defp cast(value, "integer"),
    do: with({n, ""} <- Integer.parse(value), do: n, else: (_ -> value))

  defp cast(value, "number"), do: with({n, ""} <- Float.parse(value), do: n, else: (_ -> value))
  defp cast("true", "boolean"), do: true
  defp cast("false", "boolean"), do: false

  defp cast(value, type) when type in ["object", "array"] do
    case Jason.decode(value) do
      {:ok, decoded} -> decoded
      _ -> value
    end
  end

  defp cast(value, _type), do: value

  # `todos` and `metadata` matter once real middleware runs: TodoList reads the
  # first, and an agent whose behaviour depends on metadata a middleware wrote
  # cannot be reproduced without the second.
  defp put_state(input, _key, nil), do: input
  defp put_state(input, _key, ""), do: input

  defp put_state(input, key, raw) do
    case Jason.decode(raw) do
      {:ok, value} -> Map.put(input, key, value)
      {:error, _} -> input
    end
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
    ~H"""
    <form phx-change="fixture_change" phx-submit="fixture_save">
      <div class="ab-card">
        <h2>Name</h2>
        <input name="name" value={@form["name"]} placeholder="What this input is" required />
        <textarea name="description" rows="2" placeholder="Why it exists, for the next person">{@form["description"]}</textarea>
      </div>

      <%= if @kind == :tool do %>
        <.arguments_fields form={@form} contract={@contract} />
      <% else %>
        <.message_fields form={@form} />
        <.context_fields form={@form} definition={@definition} />
        <.state_fields form={@form} />
        <.tools_card definition={@definition} catalog={@catalog} prefix={@prefix} />
      <% end %>

      <div class="ab-row">
        <button type="submit" class="ab-primary">{if @editing?, do: "Save Changes", else: "Save Fixture"}</button>
        <a href={@cancel_href}>Cancel</a>
      </div>
    </form>
    """
  end

  defp message_fields(assigns) do
    ~H"""
    <div class="ab-card">
      <h2>Messages</h2>
      <p class="ab-desc">
        The conversation this is run against — more than one turn, when what you
        are testing only shows up after a few.
      </p>

      <div :for={{message, index} <- Enum.with_index(@form["messages"])} class="ab-var">
        <div class="ab-item-head">
          <select name={"messages[#{index}][role]"}>
            <option :for={role <- ~w(user assistant system)} value={role} selected={message["role"] == role}>
              {role}
            </option>
          </select>
          <button type="button" phx-click="fixture_remove_message" phx-value-index={index} class="ab-danger">
            Remove
          </button>
        </div>
        <textarea name={"messages[#{index}][content]"} rows="3" placeholder="What is said">{message["content"]}</textarea>
      </div>

      <button type="button" phx-click="fixture_add_message">Add a Message</button>
    </div>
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
      <dl class="ab-kv">
        <dt>Todos</dt>
        <dd>
          <textarea name="todos" rows="2" placeholder={~s([{"content": "…", "status": "pending"}])}>{@form["todos"]}</textarea>
        </dd>
        <dt>Metadata</dt>
        <dd>
          <textarea name="metadata" rows="2" placeholder={~s({"conversation_title": "…"})}>{@form["metadata"]}</textarea>
        </dd>
      </dl>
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
      <p class="ab-desc">For an argument the contract does not declare, or a nested one. Wins over the fields when present.</p>
      <textarea name="arguments_json" rows="3" placeholder={~s({"path": "/tmp/x"})}>{@form["arguments_json"]}</textarea>
    </div>
    """
  end
end

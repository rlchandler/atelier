defmodule Atelier.Web.Testing.Messages do
  @moduledoc """
  A conversation as a form: one row per message, and on the rows that carry
  them, the tool calls the model made and the results the tools gave back.

  This is the one way a conversation is edited in the builder, so a message
  written by hand and a message captured from a trace look the same on the
  screen and round-trip into the same shape the runtime reads back
  (`Sagents.Persistence.StateSerializer`).

  A captured message carries more than the rows show: a status, an index, a
  content part's options. Those ride along untouched in each row's
  `"captured"` map and are merged back on save, so editing the prompt in a
  captured conversation cannot strip out what the form has no field for.
  The one thing it cannot carry is a non-text content part — an image, say —
  which has no editable form; the text parts are kept.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Schema.ToolContract

  @roles ~w(user assistant system tool)

  @typedoc "One editable message."
  @type row :: %{String.t() => term()}

  @doc "The roles a message can have."
  @spec roles() :: [String.t()]
  def roles, do: @roles

  @doc "A single blank user turn — what a new conversation starts as."
  @spec blank() :: [row()]
  def blank, do: [blank_row("user")]

  defp blank_row(role) do
    %{
      "role" => if(role in @roles, do: role, else: "user"),
      "content" => "",
      "tool_calls" => [],
      "tool_results" => [],
      "captured" => %{}
    }
  end

  ## From stored messages --------------------------------------------------------

  @doc "Rows for a stored conversation, blank when there is none."
  @spec from_input(term()) :: [row()]
  def from_input(messages) when is_list(messages) and messages != [],
    do: Enum.map(messages, &row/1)

  def from_input(_), do: blank()

  defp row(%{} = message) do
    %{
      "role" => role(message["role"]),
      "content" => text_of(message["content"]),
      "tool_calls" => message["tool_calls"] |> List.wrap() |> Enum.map(&call_row/1),
      "tool_results" => message["tool_results"] |> List.wrap() |> Enum.map(&result_row/1),
      "captured" => Map.drop(message, ["role", "content", "tool_calls", "tool_results"])
    }
  end

  defp row(text) when is_binary(text), do: %{blank_row("user") | "content" => text}
  defp row(_), do: blank_row("user")

  defp role(role) when role in @roles, do: role
  defp role(_), do: "user"

  defp call_row(%{} = call) do
    %{
      "call_id" => blank_to_new_id(call["call_id"]),
      "name" => call["name"] || "",
      "arguments" => stringify_arguments(call["arguments"]),
      "captured" => Map.drop(call, ["call_id", "name", "arguments"])
    }
  end

  defp call_row(_),
    do: %{"call_id" => new_id(), "name" => "", "arguments" => %{}, "captured" => %{}}

  defp result_row(%{} = result) do
    %{
      "tool_call_id" => result["tool_call_id"] || "",
      "name" => result["name"] || "",
      "content" => text_of(result["content"]),
      "is_error" => result["is_error"] == true,
      "captured" => Map.drop(result, ["tool_call_id", "name", "content", "is_error"])
    }
  end

  defp result_row(_),
    do: %{
      "tool_call_id" => "",
      "name" => "",
      "content" => "",
      "is_error" => false,
      "captured" => %{}
    }

  @doc """
  The text of a message's content, whatever shape it was stored in: a
  string, a list of content parts, or something structured a tool returned.
  """
  @spec text_of(term()) :: String.t()
  def text_of(nil), do: ""
  def text_of(text) when is_binary(text), do: text

  def text_of(parts) when is_list(parts) do
    parts
    |> Enum.map(&part_text/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  def text_of(other), do: Jason.encode!(other)

  defp part_text(%{"type" => "text", "content" => text}) when is_binary(text), do: text
  defp part_text(%{"type" => _other}), do: ""
  defp part_text(%{"content" => text}) when is_binary(text), do: text
  defp part_text(text) when is_binary(text), do: text
  defp part_text(_), do: ""

  # Argument values are edited as text: a string as itself, anything else as
  # its JSON, which is how it comes back through `cast_argument/2`.
  defp stringify_arguments(%{} = arguments),
    do: Map.new(arguments, fn {k, v} -> {to_string(k), stringify(v)} end)

  defp stringify_arguments(_), do: %{}

  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: Jason.encode!(value)

  ## From form params ---------------------------------------------------------------

  @doc """
  Fold a change into the rows. Params arrive as `%{"0" => %{...}}`; the order
  is the author's, so it is restored rather than trusted to map ordering.
  Each row keeps what the form does not show.
  """
  @spec from_params(term(), [row()]) :: [row()]
  def from_params(%{} = params, current) do
    params
    |> sorted()
    |> Enum.with_index()
    |> Enum.map(fn {message, index} ->
      base = Enum.at(current, index) || blank_row(message["role"])

      %{
        base
        | "role" => role(message["role"] || base["role"]),
          "content" => message["content"] || base["content"],
          "tool_calls" => calls_from(message["tool_calls"], base["tool_calls"]),
          "tool_results" => results_from(message["tool_results"], base["tool_results"])
      }
    end)
  end

  def from_params(_params, current), do: current

  defp calls_from(%{} = params, current) do
    params
    |> sorted()
    |> Enum.with_index()
    |> Enum.map(fn {call, index} ->
      base = Enum.at(current, index) || call_row(%{})

      %{
        base
        | "call_id" => blank_to_new_id(call["call_id"] || base["call_id"]),
          "name" => call["name"] || base["name"],
          "arguments" =>
            case call["arguments"] do
              %{} = arguments -> Map.new(arguments, fn {k, v} -> {k, v || ""} end)
              _ -> base["arguments"]
            end
      }
    end)
  end

  defp calls_from(_params, current), do: current

  defp results_from(%{} = params, current) do
    params
    |> sorted()
    |> Enum.with_index()
    |> Enum.map(fn {result, index} ->
      base = Enum.at(current, index) || result_row(%{})

      %{
        base
        | "tool_call_id" => result["tool_call_id"] || base["tool_call_id"],
          "name" => result["name"] || base["name"],
          "content" => result["content"] || base["content"],
          "is_error" => result["is_error"] in ["true", "on", true]
      }
    end)
  end

  defp results_from(_params, current), do: current

  defp sorted(params) do
    params
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, value} -> value end)
  end

  ## Editing ---------------------------------------------------------------------

  @doc "Apply one of the editor's own events — `msg_add`, `msg_remove`, and the rest."
  @spec update([row()], String.t(), map(), [tool()]) :: [row()]
  def update(rows, "msg_add", params, _tools), do: rows ++ [blank_row(params["role"] || "user")]

  def update(rows, "msg_remove", %{"index" => index}, _tools) do
    case List.delete_at(rows, to_index(index)) do
      [] -> blank()
      rest -> rest
    end
  end

  def update(rows, "msg_add_call", %{"index" => index}, tools) do
    first = List.first(tools)
    call = %{call_row(%{}) | "name" => (first && first.name) || ""}
    update_row(rows, index, fn row -> Map.update!(row, "tool_calls", &(&1 ++ [call])) end)
  end

  def update(rows, "msg_remove_call", %{"index" => index, "call" => call}, _tools) do
    update_row(rows, index, fn row ->
      Map.update!(row, "tool_calls", &List.delete_at(&1, to_index(call)))
    end)
  end

  # A result answers a call; the next one nothing has answered yet, from any
  # earlier turn, is the one it is for.
  def update(rows, "msg_add_result", %{"index" => index}, _tools) do
    index = to_index(index)

    result =
      case unanswered_calls(rows, index) do
        [call | _] ->
          %{result_row(%{}) | "tool_call_id" => call["call_id"], "name" => call["name"]}

        [] ->
          result_row(%{})
      end

    update_row(rows, index, fn row -> Map.update!(row, "tool_results", &(&1 ++ [result])) end)
  end

  def update(rows, "msg_remove_result", %{"index" => index, "result" => result}, _tools) do
    update_row(rows, index, fn row ->
      Map.update!(row, "tool_results", &List.delete_at(&1, to_index(result)))
    end)
  end

  def update(rows, _event, _params, _tools), do: rows

  defp update_row(rows, index, fun) do
    index = to_index(index)

    case Enum.at(rows, index) do
      nil -> rows
      row -> List.replace_at(rows, index, fun.(row))
    end
  end

  defp to_index(index) when is_integer(index), do: index
  defp to_index(index) when is_binary(index), do: String.to_integer(index)

  @doc "Calls made before `index` that no result before or at `index` answers."
  @spec unanswered_calls([row()], non_neg_integer()) :: [map()]
  def unanswered_calls(rows, index) do
    earlier = Enum.take(rows, index + 1)
    answered = earlier |> Enum.flat_map(& &1["tool_results"]) |> Enum.map(& &1["tool_call_id"])

    earlier
    |> Enum.flat_map(& &1["tool_calls"])
    |> Enum.reject(&(&1["call_id"] in answered))
  end

  ## To stored messages -----------------------------------------------------------

  @typedoc "What the editor knows about a tool: its name, and the arguments it takes."
  @type tool :: %{name: String.t(), description: String.t() | nil, variables: [map()]}

  @doc """
  The rows as messages in the runtime's shape. A row with nothing on it — no
  text, no call, no result — is dropped; a captured message keeps whatever
  the rows did not show. Arguments are cast by the tool's declared types.
  """
  @spec to_input([row()], [tool()]) :: [map()]
  def to_input(rows, tools \\ []) do
    types =
      Map.new(tools, &{&1.name, Map.new(&1.variables, fn v -> {v.name, to_string(v.type)} end)})

    rows
    |> Enum.map(&message(&1, types))
    |> Enum.reject(&is_nil/1)
  end

  defp message(row, types) do
    content = String.trim(row["content"] || "")

    calls =
      row["tool_calls"] |> List.wrap() |> Enum.reject(&(String.trim(&1["name"] || "") == ""))

    results =
      row["tool_results"] |> List.wrap() |> Enum.reject(&(&1["tool_call_id"] in [nil, ""]))

    if content == "" and calls == [] and results == [] do
      nil
    else
      (row["captured"] || %{})
      |> Map.put("role", row["role"])
      |> put_content(content)
      |> put_list("tool_calls", Enum.map(calls, &call(&1, types)))
      |> put_list("tool_results", Enum.map(results, &result/1))
    end
  end

  # A hand-written message is `role` and `content` and nothing more; a captured
  # one keeps its shape. An assistant turn that only called tools has no text.
  defp put_content(message, ""),
    do: if(map_size(message) > 1, do: Map.put(message, "content", nil), else: message)

  defp put_content(message, content), do: Map.put(message, "content", content)

  defp put_list(message, _key, []), do: message
  defp put_list(message, key, list), do: Map.put(message, key, list)

  defp call(row, types) do
    name = String.trim(row["name"])

    %{"type" => "function", "status" => "complete"}
    |> Map.merge(row["captured"] || %{})
    |> Map.merge(%{
      "call_id" => blank_to_new_id(row["call_id"]),
      "name" => name,
      "arguments" => cast_arguments(row["arguments"] || %{}, Map.get(types, name, %{}))
    })
  end

  defp result(row) do
    content = String.trim(row["content"] || "")

    %{"type" => "function"}
    |> Map.merge(row["captured"] || %{})
    |> Map.merge(%{
      "tool_call_id" => row["tool_call_id"],
      "name" => row["name"],
      "content" => if(content == "", do: nil, else: content),
      "is_error" => row["is_error"] == true
    })
  end

  # A blank argument is left out, which is how a call missing one is written.
  defp cast_arguments(arguments, types) do
    arguments
    |> Enum.reject(fn {_name, value} -> value in [nil, ""] end)
    |> Map.new(fn {name, value} -> {name, cast_argument(value, Map.get(types, name))} end)
  end

  @doc "A text field's value as the argument type the contract declares, or as JSON when it parses."
  @spec cast_argument(String.t(), String.t() | nil) :: term()
  def cast_argument(value, "string"), do: value

  def cast_argument(value, "integer"),
    do: with({n, ""} <- Integer.parse(value), do: n, else: (_ -> value))

  def cast_argument(value, "number"),
    do: with({n, ""} <- Float.parse(value), do: n, else: (_ -> value))

  def cast_argument("true", "boolean"), do: true
  def cast_argument("false", "boolean"), do: false

  def cast_argument(value, _type) do
    case Jason.decode(value) do
      {:ok, decoded} -> decoded
      _ -> value
    end
  end

  defp blank_to_new_id(id) when is_binary(id) and id != "", do: id
  defp blank_to_new_id(_), do: new_id()

  defp new_id, do: "call-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))

  @doc "What the editor offers for tool calls: the catalog's contracts for `names`."
  @spec tools_for([String.t()] | nil, [ToolContract.t()]) :: [tool()]
  def tools_for(names, catalog) do
    by_name = Map.new(catalog, &{&1.name, &1})

    names
    |> List.wrap()
    |> Enum.map(&Map.get(by_name, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.map(fn contract ->
      %{
        name: contract.name,
        description: contract.description,
        variables: ToolContract.variables(contract)
      }
    end)
  end

  ## Rendering -------------------------------------------------------------------

  attr(:rows, :list, required: true)
  attr(:tools, :list, default: [], doc: "the tools the agent offers, for calls")
  attr(:field, :string, default: "messages", doc: "the form field the rows post under")

  def rows(assigns) do
    ~H"""
    <div id={"#{@field}-rows"}>
      <div
        :for={{row, index} <- Enum.with_index(@rows)}
        class={["ab-var ab-msg", rem(index, 2) == 1 && "ab-msg-alt"]}
        id={"#{@field}-#{index}"}
      >
        <div class="ab-item-head">
          <span class="ab-facet-label">Message {index + 1}</span>
          <select name={"#{@field}[#{index}][role]"}>
            <option :for={role <- roles()} value={role} selected={row["role"] == role}>{role}</option>
          </select>
          <span :if={row["captured"] != %{}} class="ab-pill mute" title="Captured from a trace; what the form does not show is kept as recorded.">captured</span>
          <button type="button" phx-click="msg_remove" phx-value-index={index} class="ab-danger">Remove</button>
        </div>

        <textarea
          :if={row["role"] != "tool"}
          name={"#{@field}[#{index}][content]"}
          rows="8"
          placeholder={if row["role"] == "assistant", do: "What the model said — blank when it only called tools", else: "What is said"}
        >{row["content"]}</textarea>

        <%= if row["role"] == "assistant" do %>
          <.call_fields :for={{call, j} <- Enum.with_index(row["tool_calls"])} call={call} index={index} call_index={j} tools={@tools} field={@field} />
          <button :if={@tools != [] or row["tool_calls"] != []} type="button" phx-click="msg_add_call" phx-value-index={index} style="margin-top:.5rem">
            Add a tool call
          </button>
        <% end %>

        <%= if row["role"] == "tool" do %>
          <.result_fields :for={{result, j} <- Enum.with_index(row["tool_results"])} result={result} index={index} result_index={j} field={@field} />
          <% pending = unanswered_calls(@rows, index) %>
          <button type="button" phx-click="msg_add_result" phx-value-index={index} disabled={pending == []} title={if pending == [], do: "No tool call above is waiting for a result."}>
            Add a result
          </button>
          <p :if={row["tool_results"] == [] and pending == []} class="ab-desc">A tool turn answers a call from an assistant turn above it.</p>
        <% end %>
      </div>

      <div class="ab-row" style="margin-top:.6rem">
        <button type="button" phx-click="msg_add" phx-value-role="user">Add a Message</button>
        <button type="button" phx-click="msg_add" phx-value-role="assistant">Add an assistant turn</button>
        <button type="button" phx-click="msg_add" phx-value-role="tool">Add tool results</button>
      </div>
    </div>
    """
  end

  attr(:call, :map, required: true)
  attr(:index, :integer, required: true)
  attr(:call_index, :integer, required: true)
  attr(:tools, :list, required: true)
  attr(:field, :string, required: true)

  defp call_fields(assigns) do
    tool = Enum.find(assigns.tools, &(&1.name == assigns.call["name"]))
    declared = (tool && tool.variables) || []

    # The contract's parameters, then anything the captured call carried that
    # the contract does not name — an argument the model invented is worth seeing.
    keys =
      Enum.map(declared, & &1.name) ++
        (assigns.call["arguments"]
         |> Map.keys()
         |> Enum.reject(&(&1 in Enum.map(declared, fn v -> v.name end))))

    prefix = "#{assigns.field}[#{assigns.index}][tool_calls][#{assigns.call_index}]"

    assigns =
      assign(assigns,
        declared: Map.new(declared, &{&1.name, &1}),
        keys: keys,
        prefix: prefix,
        known?: not is_nil(tool)
      )

    ~H"""
    <div class="ab-call">
      <div class="ab-item-head">
        <span class="ab-facet-label">Tool call</span>
        <select name={"#{@prefix}[name]"}>
          <option :for={tool <- @tools} value={tool.name} selected={tool.name == @call["name"]}>{tool.name}</option>
          <option :if={not @known?} value={@call["name"]} selected>{@call["name"]} (not in the catalog)</option>
        </select>
        <input type="hidden" name={"#{@prefix}[call_id]"} value={@call["call_id"]} />
        <button type="button" phx-click="msg_remove_call" phx-value-index={@index} phx-value-call={@call_index} class="ab-danger">Remove</button>
      </div>
      <p :if={@keys == []} class="ab-desc">This tool takes no arguments.</p>
      <dl :if={@keys != []} class="ab-kv">
        <%= for key <- @keys do %>
          <dt>
            <span class="ab-mono">{key}</span>
            <span :if={@declared[key]} class="ab-pill mute">{@declared[key].type}</span>
            <span :if={@declared[key] && @declared[key].required} class="ab-pill warn">required</span>
          </dt>
          <dd>
            <input name={"#{@prefix}[arguments][#{key}]"} value={Map.get(@call["arguments"], key, "")} />
            <div :if={@declared[key] && @declared[key].description} class="ab-desc">{@declared[key].description}</div>
          </dd>
        <% end %>
      </dl>
    </div>
    """
  end

  attr(:result, :map, required: true)
  attr(:index, :integer, required: true)
  attr(:result_index, :integer, required: true)
  attr(:field, :string, required: true)

  defp result_fields(assigns) do
    assigns =
      assign(assigns,
        prefix: "#{assigns.field}[#{assigns.index}][tool_results][#{assigns.result_index}]"
      )

    ~H"""
    <div class="ab-call">
      <div class="ab-item-head">
        <span class="ab-facet-label">Result of</span>
        <span class="ab-mono">{@result["name"]}</span>
        <span class="ab-desc ab-mono">{String.slice(@result["tool_call_id"] || "", 0, 12)}</span>
        <input type="hidden" name={"#{@prefix}[tool_call_id]"} value={@result["tool_call_id"]} />
        <input type="hidden" name={"#{@prefix}[name]"} value={@result["name"]} />
        <button type="button" phx-click="msg_remove_result" phx-value-index={@index} phx-value-result={@result_index} class="ab-danger">Remove</button>
      </div>
      <textarea name={"#{@prefix}[content]"} rows="3" placeholder="What the tool returned">{@result["content"]}</textarea>
      <label class="ab-check">
        <input type="hidden" name={"#{@prefix}[is_error]"} value="false" />
        <input type="checkbox" name={"#{@prefix}[is_error]"} value="true" checked={@result["is_error"]} />
        <span>The tool failed</span>
      </label>
    </div>
    """
  end
end

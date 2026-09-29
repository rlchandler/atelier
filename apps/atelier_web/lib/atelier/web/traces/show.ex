defmodule Atelier.Web.Traces.Show do
  @moduledoc """
  How a trace is shown: the timeline entries, a tool call with its result, a
  payload for reading, and the small formatters the two trace screens share.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  alias Atelier.Correlation
  alias Atelier.Traces.PayloadFormatter
  alias Atelier.Traces.Timeline
  alias Atelier.Web.Files

  @doc "A trace's or a job's status."
  attr(:status, :string, required: true)

  def status(assigns) do
    ~H"""
    <span class={"ab-pill #{status_class(@status)}"}>{@status}</span>
    """
  end

  defp status_class("completed"), do: "ok"
  defp status_class("error"), do: "err"
  defp status_class("running"), do: "warn"
  defp status_class(_), do: "mute"

  @doc """
  A correlation value: a link when the host knows where it leads, text when
  it does not, and a filter button when the screen offers one.
  """
  attr(:field, :atom, required: true)
  attr(:value, :any, required: true)
  attr(:filter, :boolean, default: false)

  def correlation(assigns) do
    assigns = assign(assigns, href: Correlation.href(assigns.field, assigns.value))

    ~H"""
    <span :if={is_nil(@value)} class="ab-empty">—</span>
    <span :if={@value} class="ab-row">
      <a :if={@href} href={@href} class="ab-mono" title={to_string(@value)}>{short(@value)}</a>
      <span :if={is_nil(@href)} class="ab-mono" title={to_string(@value)}>{short(@value)}</span>
      <button
        :if={@filter}
        type="button"
        phx-click="add_filter"
        phx-value-key={@field}
        phx-value-val={@value}
        class="ab-star"
        title="Only traces with this value"
      >
        ⊕
      </button>
    </span>
    """
  end

  @doc "A captured payload, formatted for reading, with the real JSON behind a disclosure."
  attr(:data, :any, required: true)
  attr(:label, :string, default: "Payload")
  attr(:open, :boolean, default: false)

  def payload(assigns) do
    ~H"""
    <details open={@open} class="ab-var">
      <summary>{@label}</summary>
      <pre class="ab-prompt">{PayloadFormatter.format(@data)}</pre>
      <details>
        <summary class="ab-desc">raw JSON</summary>
        <pre class="ab-prompt">{PayloadFormatter.raw(@data)}</pre>
      </details>
    </details>
    """
  end

  @doc "One timeline entry: a model turn, a standalone event, or unattributed tool activity."
  attr(:entry, :any, required: true)
  attr(:trace, :map, required: true)
  attr(:fixture?, :boolean, default: false, doc: "whether a fixture can be made from a turn here")

  def entry(%{entry: {:turn, _}} = assigns) do
    ~H"""
    <% {:turn, turn} = @entry %>
    <div class="ab-card" id={"turn-#{turn.interaction.id}"}>
      <div class="ab-item-head">
        <span class="ab-facet-label">Turn {turn.number}</span>
        <span class="ab-mono ab-desc">
          {get_in(turn.interaction.payload, ["request", "provider"])}/{get_in(turn.interaction.payload, ["request", "model"])}
        </span>
        <span :if={turn.usage} class="ab-pill mute">{format_usage(turn.usage.payload)}</span>
        <span class="ab-row">
          <button :if={@fixture?} phx-click="make_fixture" phx-value-event_id={turn.interaction.id} title="Opens the new-fixture form pre-filled from this turn, for you to edit and save">
            Create fixture…
          </button>
        </span>
      </div>

      <% content = get_in(turn.interaction.payload, ["response", "content"]) %>
      <p :if={present?(content)} class="ab-prompt" style="white-space:pre-wrap">{content}</p>
      <p :if={not present?(content)} class="ab-empty">{empty_note(turn)}</p>

      <.payload data={turn.interaction.payload["request"]} label={"Request" <> message_count(turn.interaction)} />
      <.payload data={turn.interaction.payload["response"]} label="Response" />

      <div :for={group <- turn.tool_groups}>
        <.tool_group group={group} />
      </div>

      <details class="ab-var">
        <summary class="ab-desc">Copy this turn as Markdown</summary>
        <textarea rows="12" class="ab-prompt" readonly>{handoff(turn, @trace)}</textarea>
      </details>
    </div>
    """
  end

  def entry(%{entry: {:orphan_tools, _}} = assigns) do
    ~H"""
    <% {:orphan_tools, groups} = @entry %>
    <div class="ab-card">
      <div class="ab-item-head">
        <span class="ab-facet-label">Unattributed tool activity</span>
        <span class="ab-pill warn">no interaction requested these</span>
      </div>
      <p class="ab-desc">The interaction was likely shed under load, or capture started mid-turn.</p>
      <div :for={group <- groups}>
        <.tool_group group={group} />
      </div>
    </div>
    """
  end

  def entry(%{entry: {:event, %{type: "error"}}} = assigns) do
    ~H"""
    <% {:event, event} = @entry %>
    <div class="ab-card">
      <div class="ab-item-head">
        <span class="ab-pill err">error</span>
        <span class="ab-mono ab-desc">{event.payload["source"]}</span>
      </div>
      <p class="ab-mono" style="white-space:pre-wrap">{event.payload["message"]}</p>
    </div>
    """
  end

  def entry(assigns) do
    ~H"""
    <% {:event, event} = @entry %>
    <div class="ab-card">
      <div class="ab-item-head">
        <span class="ab-facet-label">{String.replace(event.type, "_", " ")}</span>
        <span class="ab-mono ab-desc">{format_time(event.inserted_at)}</span>
      </div>
      <.payload data={event.payload} />
    </div>
    """
  end

  @doc "A tool call and its result, together — the pairing is the whole point."
  attr(:group, :map, required: true)

  def tool_group(assigns) do
    ~H"""
    <div class="ab-var">
      <div class="ab-item-head">
        <button
          :if={@group.name}
          type="button"
          class="ab-tool-link ab-mono"
          phx-click="show_tool"
          phx-value-name={@group.name}
          title="Read this tool's contract"
        >
          <strong>→ {@group.name}</strong>
        </button>
        <span :if={is_nil(@group.name)} class="ab-mono"><strong>→ unknown tool</strong></span>
        <span :if={@group.error} class="ab-pill err">failed</span>
        <span :if={@group.result && @group.result.payload["is_error"]} class="ab-pill err">tool error</span>
        <span :if={Timeline.pending?(@group)} class="ab-pill warn">pending</span>
        <span :if={Timeline.tool_duration_ms(@group)} class="ab-pill mute">
          {format_duration(Timeline.tool_duration_ms(@group))}
        </span>
        <span :if={@group.inferred?} class="ab-pill mute" title="This tool reported no call id; paired by name and order.">
          inferred pairing
        </span>
      </div>

      <Files.written
        :if={@group.call && @group.name}
        tool={@group.name}
        arguments={@group.call.payload["arguments"]}
        result={@group.result && @group.result.payload["result"]}
        values={%{call_id: @group.call.id, result_id: @group.result && @group.result.id}}
      />
      <.payload :if={@group.call} data={@group.call.payload["arguments"]} label="Arguments" />
      <.payload :if={@group.result} data={@group.result.payload["result"]} label="Result" />
      <p :if={@group.error} class="ab-mono" style="white-space:pre-wrap">{@group.error.payload["error"]}</p>
      <p :if={Timeline.pending?(@group)} class="ab-empty">
        No result captured — the tool never returned, or the trace ended first.
      </p>
    </div>
    """
  end

  ## Formatters -----------------------------------------------------------------

  def format_duration(nil), do: "—"
  def format_duration(ms) when ms < 1000, do: "#{ms}ms"
  def format_duration(ms), do: "#{Float.round(ms / 1000, 1)}s"

  def format_time(nil), do: "—"
  def format_time(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M:%S")

  def format_usage(usage) when is_map(usage) do
    case {usage["input"], usage["output"]} do
      {nil, nil} -> "—"
      {input, output} -> "#{input || 0}→#{output || 0} tokens"
    end
  end

  def format_usage(_), do: "—"

  def short(nil), do: "—"
  def short(value) when is_binary(value), do: String.slice(value, 0, 8)
  def short(value), do: to_string(value)

  # A whole model turn as a self-contained Markdown document, for handing to a
  # person or a coding model: what the model said and the tools it invoked
  # first, the full request last.
  defp handoff(turn, trace) do
    response = turn.interaction.payload["response"] || %{}

    [
      "# Model turn #{turn.number} — #{trace.kind}\n\n- model: #{trace.provider}/#{trace.model}\n- trace: #{trace.id}\n- status: #{trace.status}",
      "## Model response\n\n#{response_body(response["content"], turn)}",
      "## Tool calls\n\n#{tools_body(turn.tool_groups)}",
      "## Full response object\n```json\n#{json(response)}\n```",
      "## Full request sent to the model\n```json\n#{json(turn.interaction.payload["request"])}\n```"
    ]
    |> Enum.join("\n\n")
  end

  defp response_body(content, turn),
    do: if(present?(content), do: content, else: "_#{empty_note(turn)}_")

  defp tools_body([]), do: "_None._"

  defp tools_body(groups) do
    Enum.map_join(groups, "\n\n", fn group ->
      [
        "### #{group.name || "unknown tool"}",
        group.call && "Arguments:\n```json\n#{json(decode(group.call.payload["arguments"]))}\n```",
        group.result && "Result:\n```\n#{group.result.payload["result"]}\n```",
        group.error && "Error:\n```\n#{group.error.payload["error"]}\n```"
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.join("\n")
    end)
  end

  defp decode(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) -> decoded
      _ -> value
    end
  end

  defp decode(value), do: value

  defp json(data) do
    case Jason.encode(data, pretty: true) do
      {:ok, encoded} -> encoded
      _ -> inspect(data, pretty: true, limit: :infinity)
    end
  end

  defp present?(nil), do: false
  defp present?(content) when is_binary(content), do: String.trim(content) != ""
  defp present?(_), do: true

  defp empty_note(%{tool_groups: [_ | _]}),
    do: "No text — the model only made tool calls this turn."

  defp empty_note(_turn), do: "The model returned no message text this turn."

  defp message_count(%{payload: %{"request" => %{"messages" => messages}}})
       when is_list(messages),
       do: " (#{length(messages)} messages)"

  defp message_count(_), do: ""
end

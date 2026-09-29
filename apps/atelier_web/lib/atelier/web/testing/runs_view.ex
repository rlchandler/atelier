defmodule Atelier.Web.Testing.RunsView do
  @moduledoc """
  How runs and suite runs are shown: the tables, the transcript, the comparison.

  Function components rather than a LiveView, because three LiveViews show
  runs — the testing screens, the draft editor's run dialog, and a version's —
  and two templates showing the same thing eventually disagree.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Component

  import Atelier.Web.Layouts, only: [modal: 1]

  alias Atelier.Files
  alias Atelier.Schema.Run
  alias Atelier.Web.Files, as: FilesView

  @doc "A suite run's results, one row per case."
  attr(:test_run, :map, required: true, doc: "a TestRun with `:results`")
  attr(:cases, :list, required: true)

  def suite_result(assigns) do
    ~H"""
    <dl class="ab-kv">
      <dt>Outcome</dt>
      <dd>
        <span class={"ab-pill #{if @test_run.required_failed == 0, do: "ok", else: "err"}"}>
          {@test_run.passed}/{@test_run.total} passed
        </span>
        <span :if={@test_run.required_failed > 0} class="ab-pill err">
          {@test_run.required_failed} required failing — cannot publish
        </span>
        <span :if={@test_run.skipped > 0} class="ab-pill warn">{@test_run.skipped} skipped</span>
        <span :if={@test_run.partial} class="ab-pill warn">partial — not publish evidence</span>
      </dd>
      <dt :if={@test_run.target_kind}>Against</dt>
      <dd :if={@test_run.target_kind} class="ab-mono">{target_label(@test_run)}</dd>
    </dl>

    <div class="ab-scroll">
      <table>
        <thead>
          <tr>
            <th>Case</th>
            <th>Outcome</th>
            <th>Samples</th>
            <th>Why</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={result <- @test_run.results || []}>
            <td>{case_name(@cases, result.test_case_id)}</td>
            <td>
              <span class={"ab-pill #{outcome_class(result.outcome)}"}>{result.outcome}</span>
              <span :if={result.required} class="ab-pill err">required</span>
            </td>
            <td class="ab-mono">{result.samples_passed}/{result.samples_run}</td>
            <td>
              <div :for={assertion <- result.assertion_results}>
                <span class="ab-mono">{assertion["tier"]}/{assertion["kind"]}</span>
                — {assertion["detail"]}
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc "Suite runs, newest first, with one expandable."
  attr(:test_runs, :list, required: true)
  attr(:open, :any, default: nil, doc: "the expanded TestRun with `:results`, or nil")
  attr(:cases, :list, required: true)

  def suite_runs_table(assigns) do
    ~H"""
    <p :if={@test_runs == []} class="ab-empty">No suite runs yet.</p>

    <div :if={@test_runs != []} class="ab-scroll">
      <table>
        <thead>
          <tr>
            <th>When</th>
            <th>Against</th>
            <th>Outcome</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={test_run <- @test_runs}>
            <td class="ab-mono">{when_label(test_run.started_at || test_run.inserted_at)}</td>
            <td class="ab-mono">{target_label(test_run)}</td>
            <td>
              <span class={"ab-pill #{if test_run.required_failed == 0 and test_run.failed == 0, do: "ok", else: "err"}"}>
                {test_run.passed}/{test_run.total} passed
              </span>
              <span :if={test_run.required_failed > 0} class="ab-pill err">
                {test_run.required_failed} required failing
              </span>
              <span :if={test_run.partial} class="ab-pill warn">partial</span>
            </td>
            <td>
              <button
                :if={is_nil(@open) or @open.id != test_run.id}
                phx-click="open_test_run"
                phx-value-id={test_run.id}
              >
                Results
              </button>
              <button :if={@open && @open.id == test_run.id} phx-click="close_test_run">Hide</button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>

    <div :if={@open} class="ab-var">
      <.suite_result test_run={@open} cases={@cases} />
    </div>
    """
  end

  @doc "Single runs with their review actions."
  attr(:runs, :list, required: true)
  attr(:compare_ids, :list, default: [])
  attr(:fixtures, :list, default: [])
  attr(:promotable?, :boolean, default: true)

  def runs_table(assigns) do
    ~H"""
    <p :if={@runs == []} class="ab-empty">No runs yet.</p>

    <div :if={@runs != []} class="ab-scroll">
      <table>
        <thead>
          <tr>
            <th>#</th>
            <th>Label</th>
            <th>Against</th>
            <th>Fixture</th>
            <th>Status</th>
            <th>Latency</th>
            <th>Rating</th>
            <th>Response</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={run <- @runs}>
            <td class="ab-mono">
              {run.seq}
              <span :if={run.parent_run_id} class="ab-pill mute">fork</span>
            </td>
            <td>{run.label}</td>
            <td class="ab-mono">{target_label(run)}</td>
            <td>{fixture_name(@fixtures, run.fixture_id)}</td>
            <td>
              <span class={"ab-pill #{if run.status == "completed", do: "ok", else: "err"}"}>{run.status}</span>
              <span class="ab-pill mute">{run.mode}</span>
            </td>
            <td class="ab-mono">{run.latency_ms && "#{run.latency_ms}ms"}</td>
            <td class="ab-mono">
              <button :for={n <- 1..5} phx-click="rate" phx-value-run_id={run.id} phx-value-rating={n} class="ab-star">
                {if run.rating && run.rating >= n, do: "★", else: "☆"}
              </button>
            </td>
            <td>
              <span class="ab-clamp" title={run.error || Run.response_text(run)}>
                {run.error || String.slice(Run.response_text(run), 0, 200)}
              </span>
              <span :if={turn_count(run) > 1} class="ab-pill mute">{turn_count(run)} turns</span>
            </td>
            <td>
              <span class="ab-row">
                <button phx-click="show_run" phx-value-run_id={run.id}>Transcript</button>
                <button phx-click="fork" phx-value-run_id={run.id}>Fork</button>
                <button :if={@promotable?} phx-click="promote" phx-value-run_id={run.id}>Make a Case</button>
                <button phx-click="toggle_compare" phx-value-run_id={run.id}>
                  {if run.id in @compare_ids, do: "Selected", else: "Compare"}
                </button>
              </span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc """
  The whole run, in order. "Why did it do that" is the question a run exists
  to answer, and the answer is in the turns rather than in the last message —
  which is all the runs table has room to show.
  """
  attr(:run, :map, required: true)
  attr(:nodes, :list, default: [], doc: "a composition run's node runs, when it has them")
  attr(:file, :map, default: nil, doc: "a written file being read, over the transcript")

  def transcript_modal(assigns) do
    ~H"""
    <.modal title="Transcript" on_close="close_transcript">
      <%!-- Inside the transcript's panel, so a click in the file modal is not
            a click away from the transcript. --%>
      <FilesView.file_modal :if={@file} file={@file} />
      <dl class="ab-kv">
        <dt>Mode</dt>
        <dd>
          <span class="ab-pill mute">{execution(@run)["mode"]}</span>
          <span :if={execution(@run)["stubbed_tools"] != []} class="ab-pill warn">
            stubbed: {Enum.join(execution(@run)["stubbed_tools"], ", ")}
          </span>
        </dd>
        <dt :if={@run.target_kind}>Against</dt>
        <dd :if={@run.target_kind} class="ab-mono">{target_label(@run)}</dd>
        <dt :if={execution(@run)["middleware"] != []}>Middleware</dt>
        <dd :if={execution(@run)["middleware"] != []} class="ab-mono ab-desc">
          {Enum.join(execution(@run)["middleware"], ", ")}
        </dd>
        <dt :if={@run.error}>Error</dt>
        <dd :if={@run.error} class="ab-mono">{@run.error}</dd>
      </dl>

      <%= if @nodes != [] do %>
        <div :for={node <- @nodes} class="ab-var">
          <div class="ab-item-head">
            <span class="ab-facet-label">{node.node_label || node.node_id}</span>
            <strong>{node.label}</strong>
            <span :if={node.iteration && node.iteration > 1} class="ab-pill warn">
              attempt {node.iteration}
            </span>
            <span class={"ab-pill #{if node.status == "completed", do: "ok", else: "err"}"}>
              {node.status}
            </span>
          </div>
          <.turns run={node} />
        </div>
      <% else %>
        <.turns run={@run} />
      <% end %>

      <:footer>
        <button type="button" phx-click="close_transcript" class="ab-primary">Done</button>
      </:footer>
    </.modal>
    """
  end

  defp turns(assigns) do
    ~H"""
    <p :if={interactions(@run) == []} class="ab-empty">
      Nothing recorded — this run predates the transcript, or it never reached the model.
    </p>

    <div :for={{turn, index} <- Enum.with_index(interactions(@run), 1)} class="ab-var">
      <div class="ab-item-head">
        <span class="ab-facet-label">Turn {index}</span>
      </div>

      <p :if={content(turn) != ""} class="ab-desc">{content(turn)}</p>

      <div :for={{call, call_index} <- Enum.with_index(turn["tool_calls"] || [])} class="ab-desc">
        <span class="ab-mono">→ {call["name"]}</span>
        <span class="ab-mono">{Jason.encode!(call["arguments"] || %{})}</span>
        <FilesView.written
          :if={is_binary(call["name"])}
          tool={call["name"]}
          arguments={call["arguments"]}
          result={result_for(@run, call, call_index, index - 1)}
          values={%{run_id: @run.id, turn: index - 1, call: call_index}}
        />
      </div>

      <div :for={result <- turn["tool_results"] || []} class="ab-desc">
        <span class={"ab-pill #{if result["is_error"], do: "err", else: "ok"}"}>← {result["name"]}</span>
        <span class="ab-mono ab-clamp" title={result["content"]}>{result["content"]}</span>
      </div>
    </div>
    """
  end

  @doc "Two runs side by side: what changed in the request, and in the answer."
  attr(:comparison, :map, required: true)

  def comparison(assigns) do
    ~H"""
    <p :if={@comparison["same_definition"]} class="ab-empty">
      Same definition and same input — this is a spread of samples, not a change.
    </p>

    <dl class="ab-kv">
      <dt>Latency</dt>
      <dd class="ab-mono">{@comparison["latency"]["from"]}ms &rarr; {@comparison["latency"]["to"]}ms</dd>
      <dt>Lines</dt>
      <dd class="ab-mono">
        +{@comparison["response_summary"].added} &minus;{@comparison["response_summary"].removed}
      </dd>
    </dl>

    <div :if={@comparison["request"] != []}>
      <h2>Request</h2>
      <ul class="ab-mono">
        <li :for={change <- @comparison["request"]}>{change["key"]}</li>
      </ul>
    </div>

    <h2>Response</h2>
    <div class="ab-diff">
      <div :for={{op, line} <- @comparison["response"]} class={"ab-diff-" <> to_string(op)}>{marker(op)}{line}</div>
    </div>
    """
  end

  ## Helpers --------------------------------------------------------------------

  @doc "Two selected runs, oldest first so the diff reads forwards."
  def compare(runs, [_, _] = ids) do
    case runs |> Enum.filter(&(&1.id in ids)) |> Enum.sort_by(& &1.seq) do
      [base, candidate] -> Atelier.Runs.compare(base, candidate)
      _ -> nil
    end
  end

  def compare(_runs, _ids), do: nil

  @doc "\"v7\", \"draft\", \"unsaved draft\" — the target as recorded."
  def target_label(%{target_kind: nil}), do: "—"
  def target_label(%{target_kind: "version", target_ref: ref}), do: "v#{ref}"
  def target_label(%{target_kind: "draft"}), do: "draft"
  def target_label(%{target_kind: "working"}), do: "unsaved draft"
  def target_label(%{target_kind: "contract", target_ref: ref}), do: "contract v#{ref}"

  def target_label(%{target_kind: "composition_version", target_ref: ref}),
    do: "composition v#{ref}"

  def target_label(%{target_kind: "captured"}), do: "as captured"
  def target_label(%{target_kind: kind}), do: kind

  def case_name(cases, id) do
    case Enum.find(cases, &(&1.id == id)) do
      nil -> "(retired case)"
      test_case -> test_case.name
    end
  end

  def fixture_name(_fixtures, nil), do: "—"

  def fixture_name(fixtures, id) do
    case Enum.find(fixtures, &(&1.id == id)) do
      nil -> "(deleted)"
      fixture -> fixture.name
    end
  end

  def outcome_class("pass"), do: "ok"
  def outcome_class("fail"), do: "err"
  def outcome_class(_), do: "warn"

  def execution(%{execution: execution}) when is_map(execution), do: execution
  def execution(_run), do: %{"mode" => "replay", "middleware" => [], "stubbed_tools" => []}

  def interactions(run), do: execution(run)["interactions"] || []

  @doc """
  What the tool answered a given call, from a run's transcript.

  Results carry no call id in a run, only a name, so the Nth call of a tool
  is paired with the Nth result of that name across the whole run.
  """
  @spec result_for(map(), map(), non_neg_integer(), non_neg_integer()) :: String.t() | nil
  def result_for(run, call, call_index, turn_index) do
    turns = interactions(run)
    name = call["name"]
    same_name = &(&1["name"] == name)

    earlier =
      turns
      |> Enum.take(turn_index)
      |> Enum.flat_map(&(&1["tool_calls"] || []))
      |> Enum.count(same_name)

    this_turn =
      turns
      |> Enum.at(turn_index, %{})
      |> Map.get("tool_calls", [])
      |> Enum.take(call_index)
      |> Enum.count(same_name)

    turns
    |> Enum.flat_map(&(&1["tool_results"] || []))
    |> Enum.filter(same_name)
    |> Enum.at(earlier + this_turn)
    |> case do
      %{"content" => content} -> content
      _ -> nil
    end
  end

  @doc "What a run's call wrote to `path`, for the file modal's comparison."
  @spec captured_in_run(map(), String.t(), non_neg_integer(), non_neg_integer()) ::
          String.t() | nil
  def captured_in_run(run, path, turn_index, call_index) do
    calls = run |> interactions() |> Enum.at(turn_index, %{}) |> Map.get("tool_calls", [])

    case Enum.at(calls, call_index) do
      %{"name" => name} = call when is_binary(name) ->
        name
        |> Files.written(call["arguments"], result_for(run, call, call_index, turn_index))
        |> Files.captured(path)

      _ ->
        nil
    end
  end

  def content(turn), do: get_in(turn, ["response", "content"]) || ""
  def turn_count(run), do: length(interactions(run))

  def suite_summary(test_run) do
    base = "#{test_run.passed}/#{test_run.total} passed"

    cond do
      test_run.required_failed > 0 ->
        base <> " — #{test_run.required_failed} required failing, so this cannot be published."

      test_run.partial ->
        base <> " — a partial run, so not publish evidence."

      true ->
        base <> "."
    end
  end

  defp when_label(nil), do: "—"
  defp when_label(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")

  defp marker(:eq), do: "  "
  defp marker(:del), do: "- "
  defp marker(:ins), do: "+ "
end

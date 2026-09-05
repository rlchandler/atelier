defmodule Atelier.Web.ExperimentController do
  @moduledoc """
  An experiment's downloads: the JSON export, and a comparison as markdown.

  The export is the sharing mechanism — a reviewer imports it and iterates on
  their own keys — so it has to round-trip through `Atelier.Experiments.import/3`.
  The comparison is a handoff: what changed between two runs, in a form that
  can be pasted into a change request or a ticket.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  alias Atelier.Experiments
  alias Atelier.Runs
  alias Atelier.Schema.Run
  alias Atelier.Web.Testing.RunsView

  def export(conn, %{"id" => id}) do
    case Experiments.get(id) do
      nil ->
        send_resp(conn, 404, "Not Found")

      experiment ->
        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header(
          "content-disposition",
          ~s(attachment; filename="experiment-#{id}.json")
        )
        |> send_resp(200, Jason.encode!(Experiments.export(experiment), pretty: true))
    end
  end

  @doc """
  Two runs compared, as markdown. `a` and `b` name the runs; without them the
  baseline is compared to the chosen run, or to the latest when nothing has
  been chosen yet.
  """
  def compare(conn, %{"id" => id} = params) do
    with %{} = experiment <- Experiments.get(id),
         {%Run{} = base, %Run{} = candidate} <- pair(experiment, params) do
      conn
      |> put_resp_content_type("text/markdown")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="experiment-#{id}-compare.md")
      )
      |> send_resp(200, markdown(experiment, base, candidate))
    else
      _ -> send_resp(conn, 404, "Not Found")
    end
  end

  defp pair(experiment, params) do
    runs = Experiments.runs(experiment)
    by_id = fn id -> id && Enum.find(runs, &(&1.id == id)) end

    base = by_id.(params["a"]) || by_id.(experiment.baseline_run_id) || List.first(runs)
    candidate = by_id.(params["b"]) || by_id.(experiment.chosen_run_id) || List.last(runs)

    if base && candidate && base.id != candidate.id, do: {base, candidate}, else: nil
  end

  defp markdown(experiment, base, candidate) do
    comparison = Runs.compare(base, candidate)

    request_changes =
      case comparison["request"] do
        [] -> "_No change to the request — a spread of samples._\n"
        changes -> Enum.map_join(changes, "\n", &"- `#{&1["key"]}`") <> "\n"
      end

    response_diff =
      Enum.map_join(comparison["response"], "\n", fn {op, line} -> marker(op) <> line end)

    """
    # #{experiment.title}

    #{experiment.hypothesis || ""}

    **#{name(base)}** → **#{name(candidate)}** · latency #{comparison["latency"]["from"]}ms → #{comparison["latency"]["to"]}ms · +#{comparison["response_summary"].added} −#{comparison["response_summary"].removed} lines

    ## Request

    #{request_changes}
    ## System prompt (#{name(candidate)})

    ```
    #{candidate.request["system"] || ""}
    ```

    ## Response

    ```diff
    #{response_diff}
    ```
    """
  end

  defp name(%Run{} = run), do: run.label || "run #{run.seq}"

  defp marker(:eq), do: "  "
  defp marker(:del), do: "- "
  defp marker(:ins), do: "+ "

  # Keep RunsView referenced for the labels it exports, so the two renderings
  # of a target cannot drift.
  @doc false
  def target_label(run), do: RunsView.target_label(run)
end

defmodule Atelier.Web.RunsController do
  @moduledoc """
  Two runs compared, as a markdown file: what changed in the request, and
  what changed in the answer, in a form that pastes into a change request or
  a ticket.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  alias Atelier.Fixtures
  alias Atelier.Runs
  alias Atelier.Schema.Run

  @doc "`a` and `b` name the runs; `a` is the one `b` is read against."
  def compare(conn, %{"agent_key" => key, "a" => a, "b" => b}) do
    with %Run{} = base <- Runs.get(a),
         %Run{} = candidate <- Runs.get(b),
         true <- base.id != candidate.id do
      conn
      |> put_resp_content_type("text/markdown")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="#{key}-runs-#{base.seq}-#{candidate.seq}.md")
      )
      |> send_resp(200, markdown(key, base, candidate))
    else
      _ -> send_resp(conn, 404, "Not Found")
    end
  end

  def compare(conn, _params), do: send_resp(conn, 404, "Not Found")

  defp markdown(key, base, candidate) do
    comparison = Runs.compare(base, candidate)

    fixture =
      case candidate.fixture_id || base.fixture_id do
        nil -> nil
        id -> Fixtures.get(id)
      end

    request_changes =
      case comparison["request"] do
        [] -> "_No change to the request — a spread of samples._\n"
        changes -> Enum.map_join(changes, "\n", &"- `#{&1["key"]}`") <> "\n"
      end

    response_diff =
      Enum.map_join(comparison["response"], "\n", fn {op, line} -> marker(op) <> line end)

    """
    # #{key} · #{name(base)} → #{name(candidate)}

    #{(fixture && "Input: #{fixture.name}" <> if(fixture.description, do: " — #{fixture.description}", else: "")) || ""}

    latency #{comparison["latency"]["from"]}ms → #{comparison["latency"]["to"]}ms · +#{comparison["response_summary"].added} −#{comparison["response_summary"].removed} lines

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

  defp name(%Run{} = run), do: "#{run.label || "run"} (##{run.seq})"

  defp marker(:eq), do: "  "
  defp marker(:del), do: "- "
  defp marker(:ins), do: "+ "
end

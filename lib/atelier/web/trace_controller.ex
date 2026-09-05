defmodule Atelier.Web.TraceController do
  @moduledoc """
  A trace's JSON export.

  Exports from a production trace contain production prompts and responses —
  customer data, even after redaction, which cannot scrub free text. The host's
  pipeline in front of the mount is what gates it; this only serves the file.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  alias Atelier.Traces

  def export(conn, %{"id" => id}) do
    case Traces.export(id) do
      {:ok, payload} ->
        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header("content-disposition", ~s(attachment; filename="trace-#{id}.json"))
        |> send_resp(200, Jason.encode!(payload, pretty: true))

      {:error, :not_found} ->
        send_resp(conn, 404, "Not Found")
    end
  end
end

defmodule Atelier.Web.BundleController do
  @moduledoc """
  This database as one downloadable bundle.

  A backup somebody can take without shell access, which is what makes "the
  database is the only copy of your prompts" a decision rather than a hope. It
  is the same artifact `mix atelier.snapshot` writes and the same one
  `mix atelier.import` and the migration read.

  Everything in it is what the builder already shows on screen, so the host's
  pipeline in front of the mount is the gate; this only serves the file.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  def download(conn, params) do
    label = params["label"]
    stamp = DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601()

    bundle = Atelier.export_bundle(label: label)

    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header(
      "content-disposition",
      ~s(attachment; filename="atelier-#{stamp}.json")
    )
    |> send_resp(200, bundle)
  end
end

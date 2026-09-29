defmodule Atelier.Web.BundleController do
  @moduledoc """
  A downloadable bundle: this database, one agent, or one composition.

  A backup somebody can take without shell access, which is what makes "the
  database is the only copy of your prompts" a decision rather than a hope. It
  is the same artifact `mix atelier.snapshot` writes and the same one
  `mix atelier.import` and the migration read, at all three sizes.

  Everything in it is what the builder already shows on screen, so the host's
  pipeline in front of the mount is the gate; this only serves the file.

  Internal. The public API is `Atelier`.
  """

  use Phoenix.Controller, formats: [:json]

  import Plug.Conn

  def download(conn, params), do: serve(conn, "atelier", label: params["label"])

  def agent(conn, %{"agent_key" => key}) do
    case Atelier.agent(key) do
      nil -> send_resp(conn, 404, "Not Found")
      _agent -> serve(conn, filename(key), agent: key, label: "agent #{key}")
    end
  end

  def composition(conn, %{"composition_key" => key}) do
    case Atelier.composition(key) do
      nil ->
        send_resp(conn, 404, "Not Found")

      _composition ->
        serve(conn, "composition-" <> filename(key),
          composition: key,
          label: "composition #{key}"
        )
    end
  end

  defp serve(conn, name, opts) do
    stamp = DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601()

    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{name}-#{stamp}.json"))
    |> send_resp(200, Atelier.export_bundle(opts))
  end

  # An agent key carries `:` and a composition key could carry anything a person
  # typed. A filename is not a place to find out which characters this
  # someone's operating system minds.
  defp filename(key), do: String.replace(key, ~r/[^A-Za-z0-9._-]+/, "-")
end

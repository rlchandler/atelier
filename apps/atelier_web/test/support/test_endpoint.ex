defmodule Atelier.TestEndpoint do
  @moduledoc """
  A bare Phoenix endpoint, standing in for a host's. A LiveView socket, a
  cookie session, and the router; nothing else.
  """

  use Phoenix.Endpoint, otp_app: :atelier

  @session_options [
    store: :cookie,
    key: "_atelier_test_key",
    signing_salt: "atelier-test",
    same_site: "Lax"
  ]

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]
  )

  plug(Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()
  )

  plug(Plug.MethodOverride)
  plug(Plug.Head)
  plug(Plug.Session, @session_options)
  plug(Atelier.TestRouter)
end

defmodule Atelier.TestErrorHTML do
  @moduledoc false
  use Phoenix.Component

  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

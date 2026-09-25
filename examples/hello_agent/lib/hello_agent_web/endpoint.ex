defmodule HelloAgentWeb.Endpoint do
  @moduledoc """
  An ordinary Phoenix endpoint. Nothing here is for Atelier in particular:
  the builder's pages need a LiveView socket, a session, and the static
  bundle, which every LiveView application already has.
  """

  use Phoenix.Endpoint, otp_app: :hello_agent

  @session_options [
    store: :cookie,
    key: "_hello_agent_key",
    signing_salt: "hello-agent",
    same_site: "Lax"
  ]

  socket("/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: [connect_info: [session: @session_options]]
  )

  plug(Plug.Static, at: "/", from: :hello_agent, gzip: false, only: ~w(assets))

  plug(Plug.RequestId)
  plug(Plug.Telemetry, event_prefix: [:phoenix, :endpoint])

  plug(Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()
  )

  plug(Plug.MethodOverride)
  plug(Plug.Head)
  plug(Plug.Session, @session_options)
  plug(HelloAgentWeb.Router)
end

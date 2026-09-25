defmodule HelloAgentWeb.HomeController do
  @moduledoc "The root: straight to the greeting page."

  use Phoenix.Controller, formats: [:html]

  def index(conn, _params), do: redirect(conn, to: "/greet")
end

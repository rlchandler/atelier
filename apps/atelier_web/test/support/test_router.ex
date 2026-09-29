defmodule Atelier.TestRouter do
  @moduledoc """
  The builder mounted the way a host mounts it: `use Atelier.Router`, one
  `atelier/1` line behind a browser pipeline, and the transfer routes behind
  an API one. The actor comes from `Atelier.TestActor`.
  """

  use Phoenix.Router, helpers: false
  use Atelier.Router

  import Plug.Conn
  import Phoenix.Controller

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_flash)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
    plug(Atelier.TestActor)
  end

  pipeline :api do
    plug(:accepts, ["json"])
  end

  scope "/api/atelier" do
    pipe_through(:api)
    atelier_transfer("/")
  end

  # The same prefix the first host used, so a test written there reads the
  # same here.
  scope "/atelier" do
    pipe_through(:browser)
    atelier("/agents")
  end
end

defmodule Atelier.TestActor do
  @moduledoc """
  Who is at the keyboard, for the suite.

  A test that has already assigned `:atelier_actor` on its conn keeps it — that
  is how a test asks a page as a viewer or as a reviewer. Otherwise it is one
  developer with every permission, which is what the host's plug says about a
  signed-in developer.
  """

  @behaviour Plug

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{assigns: %{atelier_actor: %Atelier.Actor{}}} = conn, _opts), do: conn

  def call(conn, _opts),
    do: Plug.Conn.assign(conn, :atelier_actor, Atelier.ConnCase.default_actor())
end

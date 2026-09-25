defmodule HelloAgentWeb.Router do
  @moduledoc """
  The builder, mounted at `/atelier`.

  `atelier/2` expands inside this router rather than behind a `forward`, so
  the `:browser` pipeline applies and the LiveView socket connects the way it
  does for any other page. The only thing the library needs from the pipeline
  is an `Atelier.Actor` in `conn.assigns.atelier_actor`, which is what the
  plug below puts there.
  """

  use Phoenix.Router, helpers: false
  use Atelier.Router

  import Plug.Conn
  import Phoenix.Controller
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_flash)
    plug(:protect_from_forgery)
    plug(:put_secure_browser_headers)
    plug(HelloAgentWeb.Plugs.Actor)
  end

  scope "/" do
    pipe_through(:browser)

    get("/", HelloAgentWeb.HomeController, :index)

    # Our one page: talk to the agent.
    # Our two pages: talk to an agent, and run a chain. Separate on purpose —
    # they are two different things a host does with the library.
    live_session :pages, root_layout: {HelloAgentWeb.Layouts, :root} do
      live("/greet", HelloAgentWeb.GreetLive, :index)
      live("/story", HelloAgentWeb.StoryLive, :index)
      live("/story-driver", HelloAgentWeb.StoryDriverLive, :index)
    end

    atelier("/atelier")
  end
end

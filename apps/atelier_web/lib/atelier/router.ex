defmodule Atelier.Router do
  @moduledoc """
  Mounts the builder's screens inside a host application's router.

      defmodule MyAppWeb.Router do
        use MyAppWeb, :router
        use Atelier.Router

        scope "/" do
          pipe_through [:browser, :require_admin]
          atelier "/agents", on_mount: [MyAppWeb.RequireAdmin]
        end
      end

  This is one of the few `Atelier.*` names a host still writes, and it is a
  separate module rather than part of the main facade because a router macro has
  to be imported into a router — `use Atelier` inside a Phoenix router would
  read as something else entirely.

  ## What it gives you

    * `atelier/2` — the builder's screens, plus its read-only tool catalog
      JSON and its MCP endpoint.
    * `atelier_transfer/1` — the inbound half of environment transfer, for
      a node that other environments push definitions to. Mount it only where you
      want that; nothing on it can reach production, but a route nobody needs is
      still a route.

  Both expand **inside** your router rather than behind a `forward`, so your
  pipelines apply, `live_session` works, and the LiveView socket connects the way
  it does for every other page in your application.

  ## Authentication is yours

  Pass `:on_mount` hooks and pipe through your own pipelines. The library has no
  idea who a user is and should not pretend to — see `Atelier.Actor` for the
  half it does model, which is what a person is *allowed to do* once you have
  said who they are.
  """

  @doc false
  defmacro __using__(_opts) do
    quote do
      import Atelier.Web.Router,
        only: [atelier: 1, atelier: 2, atelier_transfer: 1]
    end
  end
end

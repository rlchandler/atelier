defmodule HelloAgentWeb.Plugs.Actor do
  @moduledoc """
  Who is at the keyboard, for the builder.

  The library has no idea who a user is and does not try to find out: a host
  authenticates however it does and hands over an `Atelier.Actor`, which says
  what that person may do — view, draft, execute, approve, publish. This
  example has no sign-in, so everyone is one developer with every permission.
  A real host builds the actor from its signed-in user, here.
  """

  @behaviour Plug

  alias Atelier.Actor

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    actor = Actor.new("developer", name: "Developer", permissions: Actor.permissions())
    Plug.Conn.assign(conn, :atelier_actor, actor)
  end
end

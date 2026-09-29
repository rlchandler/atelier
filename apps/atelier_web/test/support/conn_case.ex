defmodule Atelier.ConnCase do
  @moduledoc """
  A test that makes requests to the builder's screens through the suite's
  endpoint. `conn` arrives as a developer with every permission;
  `as_actor/2` changes who is asking.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint Atelier.TestEndpoint

      import Plug.Conn
      import Phoenix.ConnTest
      import Atelier.ConnCase
      import Atelier.Test.DataCase, only: [errors_on: 1]
    end
  end

  setup tags do
    Atelier.Test.DataCase.setup_sandbox(tags)
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc "The actor a request carries when the test has not said otherwise."
  def default_actor,
    do:
      Atelier.Actor.new("developer", name: "Developer", permissions: Atelier.Actor.permissions())

  @doc "Make requests as `actor` — a viewer, an author, a reviewer."
  def as_actor(conn, %Atelier.Actor{} = actor), do: Plug.Conn.assign(conn, :atelier_actor, actor)
end

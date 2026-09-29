defmodule Atelier.Test.DataCase do
  @moduledoc """
  A test against the database, in a sandbox, with the resolver cache cleared
  before and after so one test's publish is not the next test's definition.

  The repo is `config :atelier, repo:` — whichever one this suite configured.
  It used to be a module named here, which was fine while there was one suite
  and wrong the moment the packages became separate: each repository's suite
  stands up its own repo, exactly as a host does.

  Test support. A host's suite may use it; nothing in application code should.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Atelier.Test.DataCase
    end
  end

  setup tags do
    Atelier.Test.DataCase.setup_sandbox(tags)
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    :ok
  end

  @doc "Check out a sandbox connection; shared with other processes unless the test is async."
  def setup_sandbox(tags) do
    pid =
      Ecto.Adapters.SQL.Sandbox.start_owner!(Atelier.Config.repo!(), shared: not tags[:async])

    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc "Changeset errors as a map of messages."
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end

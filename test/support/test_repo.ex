defmodule Atelier.TestRepo do
  @moduledoc """
  The repo this package's suite runs against. A host brings its own.

  One per repository, and deliberately not shipped with the test kit: a repo is
  a concrete thing an application owns, and `Atelier.Test.DataCase` asks
  `config :atelier, repo:` for it rather than naming one.
  """

  # Postgres unless `ATELIER_DB=sqlite`: the suite is the conformance suite for
  # both databases Atelier supports, and runs in full on each.
  @adapter if System.get_env("ATELIER_DB") == "sqlite",
             do: Ecto.Adapters.SQLite3,
             else: Ecto.Adapters.Postgres

  use Ecto.Repo, otp_app: :atelier, adapter: @adapter
end

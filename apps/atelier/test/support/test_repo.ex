defmodule Atelier.TestRepo do
  @moduledoc "The repo the library's own suite runs against. A host brings its own."
  use Ecto.Repo, otp_app: :atelier, adapter: Ecto.Adapters.Postgres
end

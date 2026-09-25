defmodule HelloAgent.Tools.Clock do
  @moduledoc """
  The one tool: what time it is.

  The contract — the name and the schema the model sees — is a row in the
  catalog, imported by `priv/repo/migrations/*_import_hello.exs`. This is the
  other half: the code, reviewed here rather than authored in a browser.
  `inputs/0` and `output/0` say what this code reads and returns, and the
  library checks that against the contract.
  """

  @behaviour Atelier.Tool

  @impl true
  def name, do: "clock"

  @impl true
  def inputs, do: []

  @impl true
  def output, do: %{"type" => "string", "description" => "The current UTC time, ISO 8601."}

  @impl true
  def run(_args, _context) do
    {:ok, DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}
  end
end

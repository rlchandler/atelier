defmodule Atelier.Test.Tools.CodeScan do
  @moduledoc "A stand-in for the `code_scan` contract: declares what the contract asks, does nothing."

  @behaviour Atelier.Tool

  @impl true
  def name, do: "code_scan"

  @impl true
  def inputs, do: ["path"]

  @impl true
  def output,
    do: %{"type" => "string", "description" => "A summary of the repository at that path."}

  @impl true
  def run(args, _context), do: {:ok, "code_scan stub: " <> Jason.encode!(args)}
end

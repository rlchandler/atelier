defmodule Atelier.Test.Tools.RunInfracost do
  @moduledoc "A stand-in for the `run_infracost` contract: declares what the contract asks, does nothing."

  @behaviour Atelier.Tool

  @impl true
  def name, do: "run_infracost"

  @impl true
  def inputs, do: ["path"]

  @impl true
  def output, do: %{"type" => "string", "description" => "A cost summary."}

  @impl true
  def run(args, _context), do: {:ok, "run_infracost stub: " <> Jason.encode!(args)}
end

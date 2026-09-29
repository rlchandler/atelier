defmodule Atelier.Test.Tools.RunOpentofu do
  @moduledoc "A stand-in for the `run_opentofu` contract: declares what the contract asks, does nothing."

  @behaviour Atelier.Tool

  @impl true
  def name, do: "run_opentofu"

  @impl true
  def inputs, do: ["command", "workingDir", "vars", "planFile", "autoApprove", "extraArgs"]

  @impl true
  def output, do: %{"type" => "string", "description" => "JSON carrying ok, stdout and stderr."}

  @impl true
  def run(args, _context), do: {:ok, "run_opentofu stub: " <> Jason.encode!(args)}
end

defmodule Atelier.Test.Tools.WriteTerraformFile do
  @moduledoc "A stand-in for the `write_terraform_file` contract: declares what the contract asks, does nothing."

  @behaviour Atelier.Tool

  @impl true
  def name, do: "write_terraform_file"

  @impl true
  def inputs, do: ["file_path", "terraform_code", "overwrite"]

  @impl true
  def output,
    do: %{
      "type" => "string",
      "description" => "JSON naming the path written and the bytes written."
    }

  @impl true
  def run(args, _context), do: {:ok, "write_terraform_file stub: " <> Jason.encode!(args)}
end

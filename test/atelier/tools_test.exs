defmodule Atelier.Tools.ScaffoldTest do
  use ExUnit.Case, async: true

  alias Atelier.Schema.ToolContract
  alias Atelier.Tools.Scaffold

  defp contract(overrides \\ %{}) do
    struct(
      %ToolContract{
        name: "run_infracost",
        description: "Estimates monthly cost from a Terraform plan.",
        input_schema: %{
          "type" => "object",
          "properties" => %{
            "path" => %{"type" => "string"},
            "format" => %{"type" => "string"}
          }
        }
      },
      overrides
    )
  end

  test "generates a module that names the contract and implements the behaviour" do
    source = Scaffold.implementation(contract())

    assert source =~ "defmodule MyApp.Tools.RunInfracost do"
    assert source =~ ~s(def name, do: "run_infracost")
    assert source =~ "@behaviour Atelier.Tool"
    assert source =~ "def run(args, _context)"
  end

  test "declares the schema's arguments as inputs, so the fulfilment check has something to read" do
    assert Scaffold.implementation(contract()) =~ ~s(def inputs, do: ["format", "path"])
    assert Scaffold.implementation(contract()) =~ "def output, do:"
  end

  test "carries the description into the moduledoc" do
    assert Scaffold.implementation(contract()) =~ "Estimates monthly cost"
  end

  test "lists the schema's arguments as a comment, sorted" do
    source = Scaffold.implementation(contract())

    assert source =~ "# Arguments from the contract:"
    assert source =~ "#   format (string)"
    assert source =~ "#   path (string)"
    assert :binary.match(source, "format") < :binary.match(source, "path")
  end

  test "says so when a contract declares no arguments" do
    source = Scaffold.implementation(contract(%{input_schema: %{"type" => "object"}}))

    assert source =~ "declares no arguments"
  end

  test "the stub fails loudly rather than pretending to work" do
    assert Scaffold.implementation(contract()) =~ "is not implemented yet"
  end

  test "generates the config line, because a module nobody listed is not a tool" do
    assert Scaffold.registration(contract()) =~
             "config :atelier, tools: [MyApp.Tools.RunInfracost]"
  end

  test "the module name is overridable for a host with its own namespace" do
    source =
      Scaffold.implementation(contract(), module: "Acme.Tools.Cost", behaviour: "Acme.Tool")

    assert source =~ "defmodule Acme.Tools.Cost do"
    assert source =~ "@behaviour Acme.Tool"
  end
end

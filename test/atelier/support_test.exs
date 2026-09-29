defmodule Atelier.SupportTest do
  @moduledoc """
  The suite's own scaffolding: the seed imports, and every tool it seeds is
  implemented. If this fails nothing else here means much.

  The half of this that served a page moved to `atelier_web`, which is where an
  endpoint now lives.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  test "the seed lands every agent, tool, and the composition, and is idempotent" do
    assert Seed.agent_keys() == Enum.sort(Enum.map(Atelier.agents(), & &1.key))

    assert Enum.map(Atelier.tools(), & &1.name) |> Enum.sort() ==
             ~w(code_scan run_infracost run_opentofu write_terraform_file)

    assert Enum.map(Seed.composition_nodes_in_order(), & &1.name) |> length() == 5

    assert Seed.composition_key()
           |> Atelier.composition_version()
           |> Map.fetch!(:topology)
           |> Atelier.Compositions.Topology.nodes()
           |> length() == 5

    # A second pass writes nothing and raises nothing.
    assert Seed.seed() == :ok
  end

  test "every seeded tool is implemented by a support module, and fulfils its contract" do
    assert Atelier.tool_problems() == []

    for name <- Atelier.tool_implementations() do
      assert Atelier.tool_fulfilment(Atelier.tool(name)) == :ok, "#{name} does not fulfil"
    end
  end
end

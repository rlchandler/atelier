defmodule Atelier.ToolCatalogTest do
  @moduledoc """
  The tool catalog, and the check that stands between a contract and production.
  Runs against the seed's contracts and the stub tools that implement them.

  The claim worth defending here is the one the migration is most likely to lose:
  a definition naming a tool nothing implements must not be publishable. That
  check used to live in `mix precommit` against the imported bundle. It now lives
  at the approval gate, and if it evaporates the failure surfaces in production,
  in front of someone who did not write it.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed

  setup do
    Seed.seed()
    :ok
  end

  describe "the catalogue the import brings" do
    test "holds a contract for every tool the registry implements" do
      assert Atelier.tools() != []
      assert Atelier.unimplemented_tools(Enum.map(Atelier.tools(), & &1.name)) == []
    end

    test "importing again writes no second copy" do
      before = length(Atelier.tools())

      Seed.seed()

      assert length(Atelier.tools()) == before
    end

    test "marks a contract ready when the implementation exists" do
      assert Atelier.tool("run_infracost").status == "ready"
      assert Atelier.tool_implementation("run_infracost")
    end

    test "starts every contract as never-invocable" do
      # Nothing declares whether a tool is safe to invoke until somebody does, and
      # the tools most worth testing are the ones most dangerous to guess about.
      refute Atelier.invocable?(Atelier.tool("run_opentofu"))
      refute Atelier.tool("run_opentofu").side_effect_free
    end
  end

  describe "the publish check" do
    test "passes for tools that exist" do
      assert Atelier.unimplemented_tools(["run_infracost", "code_scan"]) == []
    end

    test "names the tools that do not" do
      assert Atelier.unimplemented_tools(["run_infracost", "imaginary_tool"]) == [
               "imaginary_tool"
             ]
    end

    test "a contract can be authored before its implementation exists" do
      {:ok, contract} =
        Atelier.upsert_tool(
          %{
            name: "not_written_yet",
            description: "Does a thing nobody has written.",
            input_schema: %{"type" => "object"}
          },
          Atelier.Test.author()
        )

      assert contract.status == "awaiting_implementation"
      assert Atelier.unimplemented_tools(["not_written_yet"]) == ["not_written_yet"]
    end
  end

  describe "contracts" do
    test "are append-only — editing writes a new version" do
      {:ok, first} =
        Atelier.upsert_tool(
          %{name: "thing", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      {:ok, second} =
        Atelier.upsert_tool(
          %{
            name: "thing",
            description: "now described",
            input_schema: %{"type" => "object"}
          },
          Atelier.Test.author()
        )

      assert first.version == 1
      assert second.version == 2
      assert Atelier.tool("thing").version == 2
      assert length(Atelier.tool_versions("thing")) == 2
    end

    test "hash their content, so an unchanged edit is visible as unchanged" do
      {:ok, first} =
        Atelier.upsert_tool(
          %{name: "thing", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      {:ok, second} =
        Atelier.upsert_tool(
          %{name: "thing", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      assert first.content_hash == second.content_hash
    end

    test "reject a name the model could not call" do
      assert {:error, changeset} =
               Atelier.upsert_tool(
                 %{name: "Not Valid", input_schema: %{"type" => "object"}},
                 Atelier.Test.author()
               )

      assert "must be lowercase with underscores, as the model will see it" in errors_on(
               changeset
             ).name
    end

    test "reject a schema that is not a schema" do
      assert {:error, changeset} =
               Atelier.upsert_tool(
                 %{name: "thing", input_schema: %{"nope" => 1}},
                 Atelier.Test.author()
               )

      assert Enum.any?(errors_on(changeset).input_schema, &(&1 =~ "JSON Schema"))
    end
  end

  describe "invocability" do
    test "a read-only tool may be invoked" do
      {:ok, contract} =
        Atelier.upsert_tool(
          %{
            name: "reader",
            input_schema: %{"type" => "object"},
            side_effect_free: true
          },
          Atelier.Test.author()
        )

      assert Atelier.invocable?(contract)
    end

    test "a side-effecting tool may be invoked only once it declares a sandbox" do
      {:ok, unsafe} =
        Atelier.upsert_tool(
          %{name: "writer", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      refute Atelier.invocable?(unsafe)

      {:ok, sandboxed} =
        Atelier.upsert_tool(
          %{
            name: "writer",
            input_schema: %{"type" => "object"},
            sandbox_mode: %{"kind" => "temp_dir"}
          },
          Atelier.Test.author()
        )

      assert Atelier.invocable?(sandboxed)
    end
  end

  describe "reconcile/0" do
    test "picks up an implementation that arrived by deploy" do
      # Fulfilled, not merely implemented: the arguments the code reads and the
      # result it returns both match what is declared here.
      {:ok, _contract} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            inputs: [%{"name" => "path", "type" => "string", "required" => true}],
            output: %{"type" => "string", "description" => "JSON summary of the repository."}
          },
          Atelier.Test.author()
        )

      %{ready: ready} = Atelier.reconcile_tools()

      assert "code_scan" in ready
    end

    test "an implementation that does not match the contract is not ready" do
      # The failure this exists for: a contract edited in a browser and an
      # implementation edited in an editor, on different days, drifting apart
      # while the catalog reports everything as fine.
      {:ok, contract} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            inputs: [%{"name" => "repository", "type" => "string", "required" => true}],
            output: %{"type" => "string", "description" => "JSON summary."}
          },
          Atelier.Test.author()
        )

      assert contract.status == "contract_unfulfilled"

      assert {:error, problems} = Atelier.tool_fulfilment(contract)
      assert Enum.any?(problems, &(&1 =~ "requires repository"))
      assert Enum.any?(problems, &(&1 =~ "reads path"))

      # And it is the thing that stops a publish.
      assert Atelier.unfulfilled_tools(["code_scan"]) == ["code_scan"]
    end

    test "a tool nobody implements is not reported as unfulfilled" do
      # Two different problems with two different fixes. Collapsing them into
      # "broken tool" would tell the reviewer neither.
      {:ok, _} =
        Atelier.upsert_tool(
          %{name: "never_written", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      assert Atelier.unimplemented_tools(["never_written"]) == ["never_written"]
      assert Atelier.unfulfilled_tools(["never_written"]) == []
    end
  end

  describe "MCP" do
    test "serves ready contracts in the shape a client expects" do
      tools = Atelier.mcp_tools()
      names = Enum.map(tools, & &1["name"])

      assert "run_infracost" in names
      assert Enum.all?(tools, &Map.has_key?(&1, "inputSchema"))
      assert Enum.all?(tools, &Map.has_key?(&1, "description"))
    end

    test "omits a contract nothing implements" do
      {:ok, _} =
        Atelier.upsert_tool(
          %{name: "not_written_yet", input_schema: %{"type" => "object"}},
          Atelier.Test.author()
        )

      refute "not_written_yet" in Enum.map(Atelier.mcp_tools(), & &1["name"])
    end
  end

  describe "middleware as contracts" do
    # The same shape as tools, deliberately: a contract is data the builder
    # versions, a module is code the host reviews. Middleware needed it more —
    # `Definition.middleware` existed, named modules, and nothing read it, while
    # eight of nine agents recorded `[]` and plainly ran middleware in production.
    setup do
      Atelier.seed_middleware_contracts()
      :ok
    end

    test "seeds a contract for everything the registry implements" do
      names = Enum.map(Atelier.middleware(), & &1.name)

      assert "Observability" in names
      assert "Summarization" in names
    end

    test "seeding twice does not overwrite an edited contract" do
      {:ok, edited} =
        Atelier.upsert_middleware(%{name: "Summarization", description: "Mine."})

      Atelier.seed_middleware_contracts()

      assert Atelier.middleware_contract("Summarization").description == edited.description
    end

    test "a contract says what a middleware is, and mandates nothing" do
      # Locking is gone: it existed for the capture middleware, which the
      # runtime adds to every agent it builds, so a contract describes a
      # choice rather than removing one.
      contract = Atelier.middleware_contract("Observability")

      assert contract.description =~ "Records every model request"
      refute Map.has_key?(contract, :locked)
    end

    test "names are read from either shape a definition might carry" do
      # Definitions written before contracts name a module; the last segment is
      # the name, which is how the contracts were seeded from them.
      assert Atelier.middleware_names([%{"name" => "Summarization"}]) == ["Summarization"]

      assert Atelier.middleware_names([
               %{"module" => "Sagents.Middleware.Summarization"}
             ]) == ["Summarization"]
    end

    test "middleware nothing implements is named separately" do
      {:ok, _} = Atelier.upsert_middleware(%{name: "NeverWritten"})

      assert Atelier.unimplemented_middleware([%{"name" => "NeverWritten"}]) ==
               ["NeverWritten"]

      assert Atelier.unimplemented_middleware([%{"name" => "Observability"}]) == []
    end
  end
end

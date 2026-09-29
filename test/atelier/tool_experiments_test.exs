defmodule Atelier.ToolExperimentsTest do
  @moduledoc """
  Exercising a tool on its own — no agent, no model, no prompt.

  The claim these defend: the schema check is available for every tool including
  the ones that must never run, and running the implementation is available only
  for tools that have said how they can be run safely. A tool with neither
  declaration is not invoked, and the absence of a declaration reads as a refusal
  rather than as permission.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Test.Seed

  # The catalog the tests check against arrives with the seed, the way a
  # host's arrives with its migration.
  setup do
    Seed.seed()
    :ok
  end

  defp tool_case(attrs) do
    Atelier.create_test_case(
      Enum.into(attrs, %{
        subject: "tool",
        origin: "ui",
        assertions: [%{"tier" => "tool_schema", "kind" => "accepts", "config" => %{}}]
      }),
      Atelier.Test.author()
    )
  end

  describe "authoring a tool case" do
    test "needs a tool, not an agent" do
      assert {:error, changeset} =
               Atelier.create_test_case(
                 %{
                   subject: "tool",
                   name: "orphan",
                   assertions: [%{"tier" => "tool_schema", "kind" => "accepts"}]
                 },
                 Atelier.Test.author()
               )

      assert "is required for a tool case" in errors_on(changeset).tool_name
    end

    test "an agent case still needs an agent" do
      assert {:error, changeset} =
               Atelier.create_test_case(
                 %{
                   name: "orphan",
                   assertions: [%{"tier" => "structural", "kind" => "no_error"}]
                 },
                 Atelier.Test.author()
               )

      assert "is required for an agent case" in errors_on(changeset).agent_id
    end

    test "tool cases are listed apart from an agent's" do
      {:ok, _} =
        tool_case(%{tool_name: "code_scan", name: "scans a path", arguments: %{"path" => "/tmp"}})

      assert [%{tool_name: "code_scan"}] = Atelier.tool_cases()
      assert Atelier.tool_cases("run_infracost") == []
    end
  end

  describe "schema conformance — available for every tool" do
    test "accepts arguments the contract declares" do
      contract = Atelier.tool("code_scan")

      assert %{valid?: true, errors: []} =
               Atelier.check_tool_args(contract, %{"path" => "/tmp/x"})
    end

    test "names the missing required argument" do
      contract = Atelier.tool("code_scan")

      assert %{valid?: false, errors: errors} = Atelier.check_tool_args(contract, %{})
      assert "missing path" in errors
    end

    test "names a wrongly-typed argument" do
      contract = Atelier.tool("code_scan")

      assert %{valid?: false, errors: errors} =
               Atelier.check_tool_args(contract, %{"path" => 42})

      assert "path should be string" in errors
    end

    test "rejects an unexpected argument when the contract forbids extras" do
      contract = Atelier.tool("code_scan")

      assert %{valid?: false, errors: errors} =
               Atelier.check_tool_args(contract, %{"path" => "/tmp", "nope" => 1})

      assert "unexpected nope" in errors
    end

    test "runs for a tool that must never be invoked" do
      # This is the point. `run_opentofu` has effects and no sandbox, so it is
      # never executed — and its contract is still worth asserting on.
      refute Atelier.invocable?(Atelier.tool("run_opentofu"))

      {:ok, test_case} =
        tool_case(%{tool_name: "run_opentofu", name: "needs a command", arguments: %{}})

      run = Atelier.run_tool_case(test_case)

      assert run.response["schema_valid"] == false
      assert run.status == "error"
    end
  end

  describe "invocation — gated" do
    test "a tool with effects and no sandbox is refused, not run" do
      {:ok, test_case} =
        tool_case(%{
          tool_name: "run_opentofu",
          name: "would apply",
          arguments: %{"command" => "plan", "workingDir" => "/tmp"},
          assertions: [%{"tier" => "tool_result", "kind" => "ok", "config" => %{}}]
        })

      run = Atelier.run_tool_case(test_case)

      assert run.status == "error"
      assert run.error =~ "has not declared a sandbox"
    end

    test "declaring a sandbox is what makes a tool invocable" do
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            input_schema: Atelier.tool("code_scan").input_schema,
            sandbox_mode: %{"kind" => "read_only"}
          },
          Atelier.Test.author()
        )

      assert Atelier.invocable?(Atelier.tool("code_scan"))
    end

    test "a schema-only case never invokes, even for an invocable tool" do
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            input_schema: Atelier.tool("code_scan").input_schema,
            side_effect_free: true
          },
          Atelier.Test.author()
        )

      {:ok, test_case} =
        tool_case(%{
          tool_name: "code_scan",
          name: "just the schema",
          arguments: %{"path" => "/nonexistent"}
        })

      run = Atelier.run_tool_case(test_case)

      # No `tool_result` assertion, so nothing ran — a case that only asks about
      # the contract should not cause an execution nobody wanted.
      assert run.response["schema_valid"]
      refute Map.has_key?(run.response, "result")
    end

    test "invalid arguments are not sent to the implementation" do
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            input_schema: Atelier.tool("code_scan").input_schema,
            side_effect_free: true
          },
          Atelier.Test.author()
        )

      {:ok, test_case} =
        tool_case(%{
          tool_name: "code_scan",
          name: "bad args",
          arguments: %{},
          assertions: [%{"tier" => "tool_result", "kind" => "ok", "config" => %{}}]
        })

      run = Atelier.run_tool_case(test_case)

      # Running a tool on arguments its contract rejects tests its tolerance for
      # garbage, not its behaviour.
      refute run.response["schema_valid"]
      refute Map.has_key?(run.response, "result")
    end

    test "a real invocation records its result" do
      {:ok, _} =
        Atelier.upsert_tool(
          %{
            name: "code_scan",
            input_schema: Atelier.tool("code_scan").input_schema,
            side_effect_free: true
          },
          Atelier.Test.author()
        )

      {:ok, test_case} =
        tool_case(%{
          tool_name: "code_scan",
          name: "scans this repo",
          arguments: %{"path" => File.cwd!()},
          assertions: [%{"tier" => "tool_result", "kind" => "ok", "config" => %{}}]
        })

      run = Atelier.run_tool_case(test_case)

      assert run.status == "completed"
      assert run.response["result"]
      assert is_integer(run.latency_ms)
    end
  end

  describe "assertions" do
    test "rejects passes when the contract rejects" do
      {:ok, test_case} =
        tool_case(%{
          tool_name: "code_scan",
          name: "must require a path",
          arguments: %{},
          assertions: [%{"tier" => "tool_schema", "kind" => "rejects", "config" => %{}}]
        })

      {:ok, test_run} = Atelier.run_tool_suite()
      [result] = Enum.filter(test_run.results, &(&1.test_case_id == test_case.id))

      assert result.outcome == "pass"
    end

    test "accepts fails when the contract rejects, and says why" do
      {:ok, test_case} =
        tool_case(%{tool_name: "code_scan", name: "wrongly hopeful", arguments: %{}})

      {:ok, test_run} = Atelier.run_tool_suite()
      [result] = Enum.filter(test_run.results, &(&1.test_case_id == test_case.id))

      assert result.outcome == "fail"
      assert [%{"detail" => detail}] = result.assertion_results
      assert detail =~ "missing path"
    end
  end

  describe "one suite, one runner, one report" do
    test "tool results land in the same tables as agent results" do
      {:ok, _} =
        tool_case(%{tool_name: "code_scan", name: "a case", arguments: %{"path" => "/tmp"}})

      {:ok, test_run} = Atelier.run_tool_suite()

      assert test_run.total == 1
      assert test_run.passed == 1
      assert [result] = test_run.results
      assert result.outcome == "pass"
    end

    test "an agent's suite does not sweep up tool cases" do
      agent = Atelier.agent(Seed.conversation_key())

      {:ok, _} =
        tool_case(%{tool_name: "code_scan", name: "a case", arguments: %{"path" => "/tmp"}})

      assert Atelier.test_cases(agent.id) == []
    end
  end
end

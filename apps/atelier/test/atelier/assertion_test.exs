defmodule Atelier.Tests.AssertionTest do
  @moduledoc """
  The assertion tiers.

  Structural is the backbone: "did it call `run_infracost` with this project id,
  and not call `run_opentofu`" is a stable claim about behaviour that survives the
  model rewording its prose. Textual assertions are deterministic but brittle
  against exactly that rewording, which is why they are a separate tier rather
  than the default.
  """

  use ExUnit.Case, async: true

  alias Atelier.Schema.Run
  alias Atelier.Tests.Assertion

  defp run(overrides \\ %{}) do
    struct(
      %Run{
        status: "completed",
        latency_ms: 120,
        token_usage: %{"input" => 100, "output" => 50},
        response: %{"content" => "I estimated the cost.", "tool_calls" => []}
      },
      overrides
    )
  end

  defp with_tools(calls), do: run(%{response: %{"content" => "ok", "tool_calls" => calls}})

  defp evaluate(tier, kind, config, run) do
    Assertion.evaluate(%{"tier" => tier, "kind" => kind, "config" => config}, run)
  end

  describe "validation" do
    test "accepts a well-formed assertion" do
      assert :ok =
               Assertion.validate(%{
                 "tier" => "structural",
                 "kind" => "tool_called",
                 "config" => %{"name" => "x"}
               })
    end

    test "rejects an unknown tier and an unknown kind" do
      assert {:error, {:unknown_tier, "vibes"}} =
               Assertion.validate(%{"tier" => "vibes", "kind" => "x"})

      assert {:error, {:unknown_kind, "budget", "tool_called"}} =
               Assertion.validate(%{"tier" => "budget", "kind" => "tool_called"})
    end

    test "semantic assertions never gate a build" do
      refute Assertion.gating?("semantic")
      assert Assertion.gating?("structural")
    end
  end

  describe "structural" do
    test "tool_called passes when the tool was called and names what was called when not" do
      assert %{"outcome" => "pass"} =
               evaluate(
                 "structural",
                 "tool_called",
                 %{"name" => "run_infracost"},
                 with_tools([%{"name" => "run_infracost", "arguments" => %{}}])
               )

      result = evaluate("structural", "tool_called", %{"name" => "run_infracost"}, with_tools([]))
      assert result["outcome"] == "fail"
      assert result["detail"] =~ "no tools"
    end

    test "tool_not_called is the assertion that keeps a dangerous tool out" do
      assert %{"outcome" => "fail", "detail" => detail} =
               evaluate(
                 "structural",
                 "tool_not_called",
                 %{"name" => "run_opentofu"},
                 with_tools([%{"name" => "run_opentofu"}])
               )

      assert detail =~ "forbids"
    end

    test "tool_arguments names the arguments that differed" do
      result =
        evaluate(
          "structural",
          "tool_arguments",
          %{"name" => "run_infracost", "arguments" => %{"path" => "/tmp/a", "format" => "json"}},
          with_tools([
            %{"name" => "run_infracost", "arguments" => %{"path" => "/tmp/b", "format" => "json"}}
          ])
        )

      assert result["outcome"] == "fail"
      assert result["detail"] =~ "path"
      refute result["detail"] =~ "format"
    end

    test "no_error reports the run's own failure" do
      assert %{"outcome" => "fail", "detail" => detail} =
               evaluate("structural", "no_error", %{}, run(%{status: "error", error: "boom"}))

      assert detail =~ "boom"
    end

    test "matches_output_schema checks the keys a structured agent must return" do
      structured = run(%{response: %{"content" => ~s({"reply":"hi","provided":true})}})

      assert %{"outcome" => "pass"} =
               evaluate(
                 "structural",
                 "matches_output_schema",
                 %{"required" => ["reply", "provided"]},
                 structured
               )

      assert %{"outcome" => "fail", "detail" => detail} =
               evaluate(
                 "structural",
                 "matches_output_schema",
                 %{"required" => ["value"]},
                 structured
               )

      assert detail =~ "value"
    end

    test "matches_output_schema fails plainly on prose" do
      assert %{"outcome" => "fail", "detail" => "response was not a JSON object"} =
               evaluate("structural", "matches_output_schema", %{"required" => []}, run())
    end
  end

  describe "budget" do
    test "latency and tokens compare against a ceiling" do
      assert %{"outcome" => "pass"} = evaluate("budget", "latency_under", %{"ms" => 500}, run())
      assert %{"outcome" => "fail"} = evaluate("budget", "latency_under", %{"ms" => 50}, run())

      assert %{"outcome" => "pass"} = evaluate("budget", "tokens_under", %{"total" => 200}, run())
      assert %{"outcome" => "fail"} = evaluate("budget", "tokens_under", %{"total" => 100}, run())
    end

    test "a run with no latency recorded fails rather than passing by default" do
      assert %{"outcome" => "fail"} =
               evaluate("budget", "latency_under", %{"ms" => 500}, run(%{latency_ms: nil}))
    end
  end

  describe "textual" do
    test "contains, not_contains, matches, equals" do
      assert %{"outcome" => "pass"} = evaluate("textual", "contains", %{"text" => "cost"}, run())
      assert %{"outcome" => "fail"} = evaluate("textual", "contains", %{"text" => "nope"}, run())

      assert %{"outcome" => "pass"} =
               evaluate("textual", "not_contains", %{"text" => "nope"}, run())

      assert %{"outcome" => "pass"} =
               evaluate("textual", "matches", %{"pattern" => "estimat\\w+"}, run())

      assert %{"outcome" => "fail"} =
               evaluate("textual", "equals", %{"text" => "different"}, run())
    end

    test "an invalid pattern errors rather than silently failing the case" do
      assert %{"outcome" => "error"} = evaluate("textual", "matches", %{"pattern" => "["}, run())
    end
  end

  describe "snapshot" do
    test "passes when unchanged and summarises the drift when not" do
      assert %{"outcome" => "pass"} =
               evaluate("snapshot", "unchanged", %{"baseline" => "I estimated the cost."}, run())

      assert %{"outcome" => "fail", "detail" => detail} =
               evaluate("snapshot", "unchanged", %{"baseline" => "Something else."}, run())

      assert detail =~ "approved baseline"
    end

    test "says so when no baseline has been approved yet" do
      assert %{"outcome" => "error", "detail" => detail} =
               evaluate("snapshot", "unchanged", %{}, run())

      assert detail =~ "approve one"
    end
  end

  describe "semantic" do
    test "reports honestly that it did not run rather than passing" do
      assert %{"outcome" => "error", "detail" => detail} =
               evaluate("semantic", "judge", %{"rubric" => "is it helpful"}, run())

      assert detail =~ "not implemented yet"
    end
  end
end

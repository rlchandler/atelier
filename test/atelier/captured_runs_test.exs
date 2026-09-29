defmodule Atelier.CapturedRunsTest do
  @moduledoc """
  What production did, kept as a run: a fixture from a captured turn arrives
  with a baseline against it, and an unchanged re-run of the captured request
  reads as a sample of that baseline rather than as a change.
  """

  use Atelier.Test.DataCase, async: false
  use Atelier.Test.ObservabilityCase

  alias Atelier.Test.Seed

  @ryan Atelier.actor("ryan", permissions: [:view, :draft])

  setup do
    Atelier.invalidate_all()
    on_exit(&Atelier.invalidate_all/0)
    Seed.seed()
    Atelier.Test.install_stub_runtime(content: "a fresh answer")

    {trace, event} =
      captured_interaction(%{
        trace: %{kind: "chat", agent_key: Seed.conversation_key()}
      })

    %{trace: trace, event: event, agent: Atelier.agent(Seed.conversation_key())}
  end

  test "a fixture from a trace carries the turn's input and a baseline run", ctx do
    {:ok, fixture} = Atelier.fixture_from_trace(ctx.trace, ctx.event, Atelier.Test.author())

    assert fixture.source == "trace"
    assert fixture.source_ref == %{"trace_id" => ctx.trace.id, "event_id" => ctx.event.id}
    assert fixture.input["messages"] == [%{"role" => "user", "content" => "hello"}]

    assert [baseline] = Atelier.runs(ctx.agent.id, fixture_id: fixture.id)
    assert baseline.label == "baseline"
    assert baseline.status == "completed"
    assert baseline.target_kind == "captured"
    assert baseline.target_ref == ctx.trace.id
    assert baseline.request["system"] == "You are a helpful assistant."
    assert Atelier.response_text(baseline) == "hi there"
  end

  test "both or neither: a trace from no agent makes no fixture" do
    before = length(Atelier.fixtures())
    {trace, event} = captured_interaction(%{trace: %{kind: "mystery", agent_key: nil}})

    assert {:error, :no_agent} = Atelier.fixture_from_trace(trace, event, Atelier.Test.author())
    # The imported fixtures are still there; this made none of its own.
    assert length(Atelier.fixtures()) == before
  end

  test "an unchanged re-run of the captured request is a sample of the baseline", ctx do
    {:ok, fixture} = Atelier.fixture_from_trace(ctx.trace, ctx.event, Atelier.Test.author())
    [baseline] = Atelier.runs(ctx.agent.id, fixture_id: fixture.id)

    {:ok, definition} = Atelier.captured_definition(ctx.agent.key, baseline.request)

    {:ok, again} =
      Atelier.fork(baseline, definition,
        target: {:captured, ctx.trace.id},
        mode: :replay,
        actor: @ryan
      )

    assert again.label == "sample 2"
    assert again.parent_run_id == baseline.id
    assert again.definition_hash == baseline.definition_hash
    assert Atelier.compare(baseline, again)["same_definition"]
  end

  test "a run of the draft against the same fixture reads against the baseline", ctx do
    {:ok, fixture} = Atelier.fixture_from_trace(ctx.trace, ctx.event, Atelier.Test.author())
    [baseline] = Atelier.runs(ctx.agent.id, fixture_id: fixture.id)

    live = Atelier.published_definition(ctx.agent.key)
    edited = %{live | system_prompt: "Be brief."}
    {:ok, run} = Atelier.run(ctx.agent.id, edited, fixture, target: {:working, "x"}, actor: @ryan)

    comparison = Atelier.compare(baseline, run)
    refute comparison["same_definition"]
    assert comparison["same_fixture"]
    assert Enum.any?(comparison["request"], &(&1["key"] == "system"))
    assert comparison["response_summary"].added > 0
  end

  test "the experiment tables are gone" do
    refute Atelier.TestRepo.query!("SELECT to_regclass('atelier_experiments') IS NOT NULL").rows ==
             [[true]]

    columns =
      Atelier.TestRepo.query!(
        "SELECT column_name FROM information_schema.columns WHERE table_name = 'atelier_runs'"
      ).rows
      |> List.flatten()

    refute "experiment_id" in columns
  end
end

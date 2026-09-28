defmodule Atelier.Compositions.PathAssertionsTest do
  @moduledoc """
  Testing a composition for the route it took.

  The answer is half of what a composition did. For a router or a supervisor
  the route is the more important half — "it took the cheap branch and never
  escalated" is the claim worth making, and no assertion about the final text
  makes it.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Compositions
  alias Atelier.Engine
  alias Atelier.Seed
  alias Atelier.Tests.Assertion

  @actor Atelier.actor("ryan", permissions: [:view, :draft, :execute])

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()
    :ok
  end

  defp node(id, label, reads, writes, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "label" => label,
        "agent_key" => Seed.conversation_key(),
        "reads" => reads,
        "writes" => writes
      },
      extra
    )
  end

  # A line, so the path is a fact rather than a scheduling accident.
  defp line_run do
    {:ok, composition, version} =
      Compositions.create(
        "line_#{System.unique_integer([:positive])}",
        "chain",
        [
          %{"label" => "Outline", "agent_key" => Seed.conversation_key()},
          %{"label" => "Draft", "agent_key" => Seed.conversation_key()},
          %{"label" => "Polish", "agent_key" => Seed.conversation_key()}
        ],
        status: "published",
        supplied: ["messages"]
      )

    {:ok, _} = Compositions.activate(composition, version)
    {:ok, run} = Engine.run(version, %{"messages" => []})
    run
  end

  defp check(run, kind, config) do
    Assertion.evaluate(
      %{"tier" => "structural", "kind" => kind, "config" => config},
      run
    )
  end

  defp outcome(run, kind, config), do: check(run, kind, config)["outcome"]
  defp detail(run, kind, config), do: check(run, kind, config)["detail"]

  describe "a path through a line" do
    setup do: %{run: line_run()}

    test "node_completed passes for a node that ran and fails for one that did not",
         %{run: run} do
      assert outcome(run, "node_completed", %{"name" => "Draft"}) == "pass"
      assert outcome(run, "node_completed", %{"name" => "Nowhere"}) == "fail"

      # The failure names the path, because "it did not complete" without
      # saying what did is a finding nobody can act on.
      assert detail(run, "node_completed", %{"name" => "Nowhere"}) =~ "Outline → Draft → Polish"
    end

    test "node_not_run is the other half of a routing claim", %{run: run} do
      assert outcome(run, "node_not_run", %{"name" => "Nowhere"}) == "pass"
      assert outcome(run, "node_not_run", %{"name" => "Polish"}) == "fail"
    end

    test "node_before asserts an order without pinning the whole path", %{run: run} do
      assert outcome(run, "node_before", %{"first" => "Outline", "then" => "Polish"}) == "pass"
      assert outcome(run, "node_before", %{"first" => "Polish", "then" => "Outline"}) == "fail"

      assert outcome(run, "node_before", %{"first" => "Outline", "then" => "Nowhere"}) == "fail"
    end

    test "path_was asserts the exact route", %{run: run} do
      assert outcome(run, "path_was", %{"nodes" => ["Outline", "Draft", "Polish"]}) == "pass"
      assert outcome(run, "path_was", %{"nodes" => ["Outline", "Polish", "Draft"]}) == "fail"
    end

    test "node_attempts_at_most passes when nothing repaired", %{run: run} do
      assert outcome(run, "node_attempts_at_most", %{"name" => "Draft", "max" => 1}) == "pass"
      assert outcome(run, "node_attempts_at_most", %{"name" => "Nowhere", "max" => 1}) == "fail"
    end
  end

  describe "a run that stopped early" do
    test "a gated run's later nodes read as not run" do
      {:ok, composition} =
        %Atelier.Schema.Composition{}
        |> Atelier.Schema.Composition.changeset(%{key: "gated_path", pattern: "chain"})
        |> Atelier.TestRepo.insert()

      {:ok, version} =
        Compositions.create_version(
          composition,
          %{
            "nodes" => [
              node("n1", "First", [], ["a"]),
              node("n2", "Second", ["a"], ["b"], %{"gate" => "approval"})
            ],
            "edges" => [%{"from" => "n1", "to" => "n2"}]
          },
          supplied: [],
          status: "published"
        )

      {:ok, _} = Compositions.activate(composition, version)
      {:ok, run} = Engine.run(version, %{})

      assert run.status == "gated"
      assert outcome(run, "node_completed", %{"name" => "First"}) == "pass"
      assert outcome(run, "node_not_run", %{"name" => "Second"}) == "pass"
      assert outcome(run, "path_was", %{"nodes" => ["First"]}) == "pass"
    end

    test "an agent run satisfies none of them, and says so rather than crashing" do
      agent = Atelier.agent(Seed.conversation_key())
      definition = Atelier.published_definition(agent.key)

      {:ok, run} =
        Atelier.Runs.run(
          Atelier.Subject.agent(agent),
          definition,
          %{"messages" => [%{"role" => "user", "content" => "hello"}]},
          actor: @actor
        )

      assert outcome(run, "node_completed", %{"name" => "Anything"}) == "fail"
      assert outcome(run, "node_not_run", %{"name" => "Anything"}) == "pass"
      assert detail(run, "node_completed", %{"name" => "Anything"}) =~ "nothing"
    end
  end

  describe "the case form" do
    test "offers the path claims for a composition and not for an agent" do
      composition =
        Enum.map(Atelier.Web.Testing.CaseForm.expectations(:composition), &elem(&1, 0))

      agent = Enum.map(Atelier.Web.Testing.CaseForm.expectations(:agent), &elem(&1, 0))

      assert "path_was" in composition
      assert "node_not_run" in composition
      refute "path_was" in agent
    end

    test "a comma-separated path round-trips through the form" do
      form =
        Atelier.Web.Testing.CaseForm.blank(:composition)
        |> Map.put("name", "takes the cheap branch")
        |> Map.put("fixture_id", Ecto.UUID.generate())
        |> Map.put("expectations", [%{"kind" => "path_was", "value" => "Outline, Draft"}])

      assert {:ok, attrs} = Atelier.Web.Testing.CaseForm.to_attrs(form, :composition)

      assert [%{"kind" => "path_was", "config" => %{"nodes" => ["Outline", "Draft"]}}] =
               attrs["assertions"]
    end
  end
end

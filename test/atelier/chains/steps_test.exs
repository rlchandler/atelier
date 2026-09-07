defmodule Atelier.Chains.StepsTest do
  @moduledoc """
  Editing a step list one change at a time, with positions that always agree
  with the order.
  """

  use ExUnit.Case, async: true

  alias Atelier.Chains.Diff
  alias Atelier.Chains.Steps

  @steps [
    %{"position" => 1, "name" => "Plan", "agent_key" => "a", "agent_version" => 1},
    %{"position" => 2, "name" => "Build", "agent_key" => "b", "agent_version" => nil},
    %{
      "position" => 3,
      "name" => "Check",
      "agent_key" => "c",
      "agent_version" => 2,
      "gate" => "approval"
    }
  ]

  describe "add/3" do
    test "appends, named after the agent when no name is given" do
      steps = Steps.add(@steps, "d", "  ")

      assert [%{"position" => 4, "name" => "d", "agent_key" => "d", "follow_live" => false}] =
               Enum.drop(steps, 3)
    end
  end

  describe "remove/2" do
    test "closes the gap it leaves" do
      assert Enum.map(Steps.remove(@steps, 2), &{&1["position"], &1["name"]}) ==
               [{1, "Plan"}, {2, "Check"}]
    end
  end

  describe "move/3" do
    test "swaps neighbours and renumbers" do
      assert Enum.map(Steps.move(@steps, 3, :up), & &1["name"]) == ["Plan", "Check", "Build"]
      assert Enum.map(Steps.move(@steps, 1, :down), & &1["name"]) == ["Build", "Plan", "Check"]
      assert Enum.map(Steps.move(@steps, 1, :down), & &1["position"]) == [1, 2, 3]
    end

    test "the ends stay put, and an unknown position changes nothing" do
      assert Steps.move(@steps, 1, :up) == @steps
      assert Steps.move(@steps, 3, :down) == @steps
      assert Steps.move(@steps, 9, :up) == @steps
    end
  end

  describe "put_settings/3" do
    test "replaces the settings from a form, blanks meaning unset" do
      [_, _, check] =
        Steps.put_settings(@steps, 3, %{
          "name" => "Verify",
          "pin" => "live",
          "handoff" => "last_message",
          "gate" => "",
          "verify" => " plan_ok ",
          "repair_max" => "2",
          "repair_step" => "Build",
          "context" => "workdir, plan_json"
        })

      assert check["name"] == "Verify"
      assert check["agent_version"] == nil
      assert check["follow_live"] == true
      assert check["handoff"] == "last_message"
      refute Map.has_key?(check, "gate")
      assert check["verify"] == "plan_ok"
      assert check["repair"] == %{"max" => 2, "step" => "Build"}
      assert check["context"] == ["workdir", "plan_json"]
    end

    test "a numeric pin pins, and leaves the other steps alone" do
      steps = Steps.put_settings(@steps, 2, %{"pin" => "4"})
      assert Enum.at(steps, 1)["agent_version"] == 4
      assert Enum.at(steps, 0) == Enum.at(@steps, 0)
    end
  end

  describe "Diff.compare/2" do
    test "says nothing changed when nothing did" do
      assert %{"identical" => true, "changed" => []} = Diff.compare(@steps, @steps)
    end

    test "names additions, removals, reorders, and pin moves in words" do
      candidate =
        @steps
        |> Steps.remove(1)
        |> Steps.add("d", "Ship")
        |> Steps.move(1, :down)
        |> Steps.put_settings(1, %{"pin" => "5"})

      %{"identical" => false, "changed" => changed} = Diff.compare(@steps, candidate)

      assert "step added: Ship" in changed
      assert "step removed: Plan" in changed
      assert Enum.any?(changed, &String.starts_with?(&1, "steps reordered:"))
      assert "Check: pin v2 → v5" in changed
    end

    test "a first publish is all additions" do
      assert %{"identical" => false, "changed" => ["step added: Plan" | _]} =
               Diff.compare(nil, @steps)
    end

    test "a settings change names the key and both values" do
      candidate = Steps.put_settings(@steps, 3, %{"gate" => "", "handoff" => "last_message"})
      %{"changed" => changed} = Diff.compare(@steps, candidate)

      assert "Check: handoff — → last_message" in changed
      assert "Check: gate approval → —" in changed
    end
  end
end

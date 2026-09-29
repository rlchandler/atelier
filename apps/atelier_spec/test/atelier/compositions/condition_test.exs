defmodule Atelier.Compositions.ConditionTest do
  @moduledoc """
  Whether an edge is taken.

  The vocabulary is closed and small, so this is most of it: what each form
  means, what a malformed one does, and the two behaviours that are judgement
  calls rather than mechanics — forgiving comparison, and how `otherwise` picks
  itself last.
  """

  use ExUnit.Case, async: true

  alias Atelier.Compositions.Condition

  describe "validity" do
    test "the forms this build can evaluate" do
      assert Condition.valid?(nil)
      assert Condition.valid?(%{"otherwise" => true})
      assert Condition.valid?(%{"key" => "route", "equals" => "refund"})
      assert Condition.valid?(%{"key" => "route", "in" => ["a", "b"]})
      assert Condition.valid?(%{"key" => "route", "matches" => "^ref"})
      assert Condition.valid?(%{"key" => "notes", "present" => true})
    end

    test "and the ones it cannot" do
      refute Condition.valid?(%{"key" => "route"})
      refute Condition.valid?(%{"equals" => "refund"})
      refute Condition.valid?(%{"key" => "route", "in" => []})
      refute Condition.valid?("route == refund")
      refute Condition.valid?(%{"key" => "route", "matches" => "([unclosed"})
    end

    test "a condition nobody can evaluate is refused rather than read as false" do
      # It is stored, versioned and reviewed, and the run it never matches in
      # reports completed. A branch that silently never runs is the worst
      # possible failure mode for a router.
      refute Condition.valid?(%{"key" => "route", "unknown_operator" => "x"})
    end
  end

  describe "matching" do
    test "equals compares trimmed and case-insensitively" do
      condition = %{"key" => "route", "equals" => "refund"}

      assert Condition.holds?(condition, %{"route" => "refund"})
      assert Condition.holds?(condition, %{"route" => "  Refund\n"})
      assert Condition.holds?(condition, %{"route" => "REFUND"})
      refute Condition.holds?(condition, %{"route" => "refunds"})
      refute Condition.holds?(condition, %{})
    end

    test "in is equals, several times" do
      condition = %{"key" => "route", "in" => ["refund", "Return"]}

      assert Condition.holds?(condition, %{"route" => "return"})
      refute Condition.holds?(condition, %{"route" => "bug"})
    end

    test "matches is a regular expression, case-insensitive" do
      condition = %{"key" => "route", "matches" => "^ref"}

      assert Condition.holds?(condition, %{"route" => "Refund please"})
      refute Condition.holds?(condition, %{"route" => "a refund"})
    end

    test "present is about having been written, not about being truthy" do
      condition = %{"key" => "notes", "present" => true}

      assert Condition.holds?(condition, %{"notes" => "anything"})
      refute Condition.holds?(condition, %{"notes" => "   "})
      refute Condition.holds?(condition, %{"notes" => ""})
      refute Condition.holds?(condition, %{})

      assert Condition.holds?(%{"key" => "notes", "present" => false}, %{})
    end

    test "otherwise is not a match on its own" do
      refute Condition.holds?(%{"otherwise" => true}, %{"route" => "anything"})
    end
  end

  describe "which edges are taken" do
    defp edges do
      [
        %{"to" => "a", "when" => %{"key" => "route", "equals" => "refund"}},
        %{"to" => "b", "when" => %{"key" => "route", "equals" => "bug"}},
        %{"to" => "c", "when" => %{"otherwise" => true}}
      ]
    end

    defp taken(state), do: edges() |> Condition.taken(state) |> Enum.map(& &1["to"])

    test "the matching branch, and not the default" do
      assert taken(%{"route" => "refund"}) == ["a"]
    end

    test "the default, when nothing else matched" do
      assert taken(%{"route" => "something else"}) == ["c"]
      assert taken(%{}) == ["c"]
    end

    test "every match, when several do — a fan-out with a condition on it" do
      both = [
        %{"to" => "a", "when" => %{"key" => "tier", "in" => ["gold", "silver"]}},
        %{"to" => "b", "when" => %{"key" => "tier", "equals" => "gold"}}
      ]

      assert both |> Condition.taken(%{"tier" => "gold"}) |> Enum.map(& &1["to"]) == ["a", "b"]
    end

    test "every edge, when none carries a condition" do
      plain = [%{"to" => "a"}, %{"to" => "b", "when" => nil}]

      assert plain |> Condition.taken(%{}) |> Enum.map(& &1["to"]) == ["a", "b"]
    end

    test "nothing at all, when a conditional edge misses and there is no default" do
      # The run settles rather than stalling: the engine skips what nothing
      # reached. A router without a default can decide nothing applies.
      strict = [%{"to" => "a", "when" => %{"key" => "route", "equals" => "refund"}}]

      assert Condition.taken(strict, %{"route" => "bug"}) == []
    end
  end

  describe "naming a form" do
    test "so a screen and a diff can say what an edge routes on" do
      assert Condition.form(nil) == "always"
      assert Condition.form(%{"otherwise" => true}) == "otherwise"
      assert Condition.form(%{"key" => "r", "equals" => "x"}) == "equals"
      assert Condition.form(%{"key" => "r", "matches" => "x"}) == "matches"
    end
  end
end

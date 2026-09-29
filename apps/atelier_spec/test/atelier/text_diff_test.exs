defmodule Atelier.TextDiffTest do
  use ExUnit.Case, async: true

  doctest Atelier.TextDiff

  alias Atelier.TextDiff

  test "identical text is all equal" do
    assert TextDiff.lines("a\nb", "a\nb") == [{:eq, "a"}, {:eq, "b"}]
    refute TextDiff.changed?("a\nb", "a\nb")
  end

  test "an inserted line is marked, and the rest stays equal" do
    assert TextDiff.lines("a\nc", "a\nb\nc") == [{:eq, "a"}, {:ins, "b"}, {:eq, "c"}]
  end

  test "a deleted line is marked" do
    assert TextDiff.lines("a\nb\nc", "a\nc") == [{:eq, "a"}, {:del, "b"}, {:eq, "c"}]
  end

  test "a changed line reads as a delete then an insert" do
    assert TextDiff.lines("hello", "goodbye") == [{:del, "hello"}, {:ins, "goodbye"}]
  end

  test "handles empty and nil on either side" do
    assert TextDiff.lines(nil, "a") == [{:ins, "a"}]
    assert TextDiff.lines("a", nil) == [{:del, "a"}]
    assert TextDiff.lines(nil, nil) == []
  end

  test "summary counts what moved" do
    ops = TextDiff.lines("a\nb\nc", "a\nx\nc\nd")

    assert %{added: 2, removed: 1} = TextDiff.summary(ops)
  end

  test "falls back to a whole-block replacement past the size it can usefully diff" do
    big_a = Enum.map_join(1..500, "\n", &"line #{&1}")
    big_b = Enum.map_join(1..500, "\n", &"other #{&1}")

    ops = TextDiff.lines(big_a, big_b)

    assert Enum.count(ops, &match?({:del, _}, &1)) == 500
    assert Enum.count(ops, &match?({:ins, _}, &1)) == 500
    refute Enum.any?(ops, &match?({:eq, _}, &1))
  end

  test "keeps common lines when reordering, rather than replacing everything" do
    ops = TextDiff.lines("intro\nbody\nend", "intro\nnew body\nend")

    assert {:eq, "intro"} in ops
    assert {:eq, "end"} in ops
    assert {:del, "body"} in ops
    assert {:ins, "new body"} in ops
  end

  describe "hunks/2" do
    test "collapses the unchanged stretches a reader would scroll past" do
      before_text = Enum.map_join(1..30, "\n", &"line #{&1}")
      after_text = String.replace(before_text, "line 15", "CHANGED")

      hunks = before_text |> TextDiff.lines(after_text) |> TextDiff.hunks(2)

      # The change, its context, and one marker standing for each stretch
      # either side of it.
      assert {:del, "line 15"} in hunks
      assert {:ins, "CHANGED"} in hunks
      assert {:eq, "line 13"} in hunks
      assert {:eq, "line 17"} in hunks
      refute {:eq, "line 1"} in hunks
      refute {:eq, "line 30"} in hunks
      assert [{:skip, 12}, {:skip, 13}] = Enum.filter(hunks, &match?({:skip, _}, &1))
    end

    test "a short stretch is left alone — collapsing it would save nothing" do
      hunks = TextDiff.lines("a\nb\nc", "a\nB\nc") |> TextDiff.hunks(2)

      refute Enum.any?(hunks, &match?({:skip, _}, &1))
      assert {:eq, "a"} in hunks and {:eq, "c"} in hunks
    end

    test "an unchanged text collapses to nothing, because there is nothing to show" do
      text = Enum.map_join(1..20, "\n", &"line #{&1}")

      assert [{:skip, 20}] = text |> TextDiff.lines(text) |> TextDiff.hunks(2)
    end
  end
end

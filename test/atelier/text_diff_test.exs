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
end

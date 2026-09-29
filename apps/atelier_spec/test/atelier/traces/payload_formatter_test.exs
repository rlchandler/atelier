defmodule Atelier.Traces.PayloadFormatterTest do
  use ExUnit.Case, async: true

  alias Atelier.Traces.PayloadFormatter, as: Formatter

  describe "the bug this fixes" do
    test "a multi-line string renders as real lines, not literal \\n" do
      payload = %{"system" => "Line one.\nLine two.\n\nLine four."}

      output = Formatter.format(payload)

      refute output =~ "\\n"
      assert output =~ "Line one."
      assert output =~ "Line four."
      # Actually spans multiple lines.
      assert length(String.split(output, "\n")) >= 4
    end

    test "quotes inside a string are not escaped" do
      payload = %{"content" => ~s(He said "hello" and left, which was a fairly long sentence.)}

      output = Formatter.format(payload)

      refute output =~ ~S(\")
      assert output =~ ~s(He said "hello" and left)
    end

    test "for comparison, Jason pretty-printing is what produced the escapes" do
      payload = %{"system" => "Line one.\nLine two."}

      # Not a criticism of Jason — escaping is what valid JSON requires. It's
      # just the wrong tool for showing a human a prompt.
      assert Formatter.raw(payload) =~ "\\n"
      refute Formatter.format(payload) =~ "\\n"
    end
  end

  describe "structure stays legible" do
    test "short strings stay inline and quoted" do
      assert Formatter.format(%{"model" => "grok-4.3"}) == ~s(model: "grok-4.3")
    end

    test "nested maps indent" do
      output = Formatter.format(%{"params" => %{"temperature" => 0.2}})

      assert output == "params:\n  temperature: 0.2"
    end

    test "lists render one item per line" do
      output = Formatter.format(%{"tools" => ["alpha", "beta"]})

      assert output =~ "tools:"
      assert output =~ ~s(- "alpha")
      assert output =~ ~s(- "beta")
    end

    test "orienting keys come first, the rest stay alphabetical" do
      output =
        Formatter.format(%{"zeta" => 1, "model" => "m", "provider" => "p", "alpha" => 2})

      positions = for key <- ~w(provider model alpha zeta), do: index_of(output, key)
      assert positions == Enum.sort(positions)
    end

    test "empty containers render compactly" do
      assert Formatter.format(%{"tools" => []}) == "tools: []"
      assert Formatter.format(%{"params" => %{}}) == "params: {}"
    end

    test "scalars render plainly" do
      assert Formatter.format(%{"a" => nil}) == "a: null"
      assert Formatter.format(%{"a" => true}) == "a: true"
      assert Formatter.format(%{"a" => 42}) == "a: 42"
    end
  end

  describe "JSON embedded in a string" do
    test "tool arguments arrive as a JSON string and are formatted, not escaped" do
      payload = %{"arguments" => ~s({"query": "check check", "limit": 5})}

      output = Formatter.format(payload)

      refute output =~ ~S(\")
      assert output =~ "query:"
      assert output =~ "limit: 5"
    end

    test "a top-level JSON string (a standalone tool-arguments payload) is parsed too" do
      # A tool call's arguments are rendered on their own — not nested in a map —
      # so the whole payload is a JSON string. It must format like any other.
      output = Formatter.format(~s({"file_path": "network.tf", "overwrite": false}))

      assert output =~ ~s(file_path: "network.tf")
      assert output =~ "overwrite: false"
      refute output =~ ~S(\")
    end

    test "a string that merely looks numeric is left alone" do
      # Retyping "5" to 5 would misrepresent what was captured.
      assert Formatter.format(%{"a" => "5"}) == ~s(a: "5")
      assert Formatter.format(%{"a" => "true"}) == ~s(a: "true")
    end

    test "malformed JSON falls back to plain string rendering" do
      output = Formatter.format(%{"a" => ~s({"broken": )})

      assert output =~ "broken"
    end
  end

  describe "pathological input" do
    test "a very long single-line string renders unquoted rather than wrapped in noise" do
      long = String.duplicate("x", 5_000)

      output = Formatter.format(%{"blob" => long})

      assert output =~ String.duplicate("x", 100)
      refute output =~ ~s("#{String.duplicate("x", 100)})
    end

    test "deep nesting terminates instead of running away" do
      deep = Enum.reduce(1..50, "leaf", fn _, acc -> %{"n" => acc} end)

      output = Formatter.format(deep)

      assert output =~ "…"
      assert String.length(output) < 10_000
    end

    test "a binary payload passes through untouched" do
      assert Formatter.format("already a string") == "already a string"
    end

    test "structs and unexpected terms don't crash the renderer" do
      assert Formatter.format(%{"at" => ~U[2026-08-06 12:00:00Z]}) =~ "2026-08-06"
      assert Formatter.format(%{"ref" => {:odd, :tuple}}) =~ "odd"
    end

    test "output is stable across repeated renders" do
      payload = %{"b" => 1, "a" => 2, "c" => %{"z" => 1, "y" => 2}}

      assert Formatter.format(payload) == Formatter.format(payload)
    end
  end

  describe "raw/1 escape hatch" do
    test "returns parseable JSON, because the formatted view is not" do
      payload = %{"system" => "multi\nline", "n" => 1}

      assert {:ok, decoded} = payload |> Formatter.raw() |> Jason.decode()
      assert decoded == payload
    end
  end

  defp index_of(output, needle) do
    case :binary.match(output, needle) do
      {position, _} -> position
      :nomatch -> -1
    end
  end
end

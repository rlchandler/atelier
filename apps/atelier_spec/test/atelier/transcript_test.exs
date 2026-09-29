defmodule Atelier.TranscriptTest do
  use ExUnit.Case, async: true

  alias Atelier.Transcript

  describe "text_of/1" do
    test "a plain string is itself" do
      assert Transcript.text_of("hello") == "hello"
    end

    test "nothing is an empty string, not nil" do
      assert Transcript.text_of(nil) == ""
    end

    test "content parts are joined by line" do
      parts = [
        %{"type" => "text", "content" => "first"},
        %{"type" => "text", "content" => "second"}
      ]

      assert Transcript.text_of(parts) == "first\nsecond"
    end

    test "a part with no text contributes nothing rather than its shape" do
      parts = [
        %{"type" => "text", "content" => "said"},
        %{"type" => "image", "content" => "data:image/png;base64,..."}
      ]

      assert Transcript.text_of(parts) == "said"
    end

    test "a part that carries content without naming a type still reads" do
      assert Transcript.text_of([%{"content" => "untyped"}]) == "untyped"
    end

    test "a list of bare strings reads as a conversation" do
      assert Transcript.text_of(["one", "two"]) == "one\ntwo"
    end

    test "a structured tool result falls back to its JSON" do
      assert Transcript.text_of(%{"rows" => [1, 2]}) == ~s({"rows":[1,2]})
    end

    test "an empty list is an empty string" do
      assert Transcript.text_of([]) == ""
    end
  end
end

defmodule Atelier.SubjectTest do
  @moduledoc """
  A subject names what a fixture, case or run is about. Item 2.4 adds a fourth
  kind, `composition`, alongside the chain it replaces.
  """

  use ExUnit.Case, async: true

  alias Atelier.Schema.Composition
  alias Atelier.Subject

  describe "composition" do
    test "is a kind" do
      assert "composition" in Subject.kinds()
    end

    test "from a struct, keeping the key for display" do
      subject = Subject.composition(%Composition{id: "c-1", key: "infra_build"})

      assert subject.kind == :composition
      assert subject.id == "c-1"
      assert subject.key == "infra_build"
    end

    test "from a bare id" do
      assert %Subject{kind: :composition, id: "c-1", key: nil} = Subject.composition("c-1")
    end

    test "records itself in its own column" do
      assert Subject.columns(Subject.composition("c-1")) ==
               %{subject: "composition", composition_id: "c-1"}
    end

    test "is read back off a row" do
      row = %{subject: "composition", composition_id: "c-1", agent_id: nil, chain_id: nil}

      assert %Subject{kind: :composition, id: "c-1"} = Subject.of(row)
    end

    test "a struct coerces without being named" do
      assert %Subject{kind: :composition} = Subject.from(%Composition{id: "c-1", key: "k"})
    end
  end

  describe "the kinds stay distinct" do
    test "a composition and a chain with the same id are not the same subject" do
      # They will never share an id in practice, but the point is that the kind
      # is part of the identity rather than decoration on it.
      refute Subject.same?(Subject.composition("x"), Subject.chain("x"))
    end

    test "each kind writes only its own column" do
      for {subject, key} <- [
            {Subject.agent("a"), :agent_id},
            {Subject.tool("t"), :tool_name},
            {Subject.composition("c"), :composition_id},
            {Subject.chain("h"), :chain_id}
          ] do
        assert Map.keys(Subject.columns(subject)) |> Enum.sort() == Enum.sort([:subject, key])
      end
    end
  end
end

defmodule Atelier.ErrorsTest do
  use ExUnit.Case, async: true

  alias Atelier.Errors

  defp changeset(types, params, required \\ []) do
    {%{}, types}
    |> Ecto.Changeset.cast(params, Map.keys(types))
    |> Ecto.Changeset.validate_required(required)
  end

  describe "sentence/1" do
    test "names the field and what it said" do
      cs = changeset(%{name: :string}, %{}, [:name])

      assert Errors.sentence(cs) == "name: can't be blank"
    end

    test "joins several fields" do
      cs = changeset(%{name: :string, key: :string}, %{}, [:name, :key])

      sentence = Errors.sentence(cs)

      assert sentence =~ "name: can't be blank"
      assert sentence =~ "key: can't be blank"
      assert sentence =~ "; "
    end

    test "interpolates the options Ecto built the message with" do
      # The four implementations this replaced all rendered the template, so a
      # length error reached the screen reading "at most %{count} character(s)".
      cs =
        %{name: :string}
        |> changeset(%{"name" => "far too long to fit"})
        |> Ecto.Changeset.validate_length(:name, max: 4)

      assert Errors.sentence(cs) == "name: should be at most 4 character(s)"
      refute Errors.sentence(cs) =~ "%{"
    end

    test "includes every message on one field" do
      cs =
        %{name: :string}
        |> changeset(%{"name" => "xy"})
        |> Ecto.Changeset.validate_length(:name, min: 5)
        |> Ecto.Changeset.validate_format(:name, ~r/^\d+$/)

      sentence = Errors.sentence(cs)

      assert sentence =~ "at least 5 character(s)"
      assert sentence =~ "has invalid format"
      assert sentence =~ ", "
    end

    test "a valid changeset has nothing to say" do
      assert Errors.sentence(changeset(%{name: :string}, %{"name" => "fine"})) == ""
    end
  end
end

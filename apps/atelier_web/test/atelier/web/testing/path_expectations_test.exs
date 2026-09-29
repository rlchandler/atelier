defmodule Atelier.Web.Testing.PathExpectationsTest do
  @moduledoc """
  The path claims a composition's case form offers.

  The assertions themselves are `atelier`'s — see
  `Atelier.Compositions.PathAssertionsTest`. What this defends is the friendly
  half: the three claims a person can make without opening the advanced
  builder, and the one place where a form field and an assertion's config
  disagree about shape.
  """

  use ExUnit.Case, async: true

  alias Atelier.Web.Testing.CaseForm

  test "offers the path claims for a composition and not for an agent" do
    composition =
      Enum.map(CaseForm.expectations(:composition), &elem(&1, 0))

    agent = Enum.map(CaseForm.expectations(:agent), &elem(&1, 0))

    assert "path_was" in composition
    assert "node_not_run" in composition
    refute "path_was" in agent
  end

  test "a comma-separated path round-trips through the form" do
    form =
      CaseForm.blank(:composition)
      |> Map.put("name", "takes the cheap branch")
      |> Map.put("fixture_id", Ecto.UUID.generate())
      |> Map.put("expectations", [%{"kind" => "path_was", "value" => "Outline, Draft"}])

    assert {:ok, attrs} = CaseForm.to_attrs(form, :composition)

    assert [%{"kind" => "path_was", "config" => %{"nodes" => ["Outline", "Draft"]}}] =
             attrs["assertions"]
  end
end

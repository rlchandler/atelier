defmodule Atelier.Web.Testing.StubsTest do
  use ExUnit.Case, async: true

  alias Atelier.Web.Testing.Stubs

  test "a box holds the reply as the tool would give it" do
    boxes = %{
      "run_infracost" => ~s({"monthly": 400}),
      "code_scan" => "three files, nothing alarming",
      "write_terraform_file" => "   "
    }

    assert Stubs.decode(boxes) == %{
             "run_infracost" => %{"monthly" => 400},
             "code_scan" => "three files, nothing alarming"
           }
  end

  test "stored stubs come back as box text and round-trip" do
    stubs = %{"run_infracost" => %{"result" => %{"monthly" => 400}}, "code_scan" => "fine"}
    assert Stubs.to_boxes(stubs) |> Stubs.decode() == stubs
  end

  test "a change merges into the boxes it did not touch" do
    assert Stubs.from_params(%{"a" => "1"}, %{"b" => "2"}) == %{"a" => "1", "b" => "2"}
    assert Stubs.from_params(nil, %{"b" => "2"}) == %{"b" => "2"}
  end
end

defmodule Atelier.CorrelationTest do
  use ExUnit.Case, async: true

  alias Atelier.Correlation
  alias Atelier.Correlation.Field

  describe "the configured declaration" do
    test "normalises what the host declared, in declaration order" do
      assert Correlation.names() ==
               [:account_id, :conversation_id, :project_id, :run_id, :oban_job_id]
    end

    test "keeps column_type distinct from field type where they differ" do
      assert %Field{field_type: :integer, column_type: :bigint} = Correlation.fetch(:oban_job_id)
    end

    test "reports only the fields that asked for an index" do
      assert Enum.map(Correlation.indexed(), & &1.name) ==
               [:account_id, :conversation_id, :run_id, :oban_job_id]

      refute :project_id in Enum.map(Correlation.indexed(), & &1.name)
    end

    test "carries index options through, so a partial index survives" do
      assert %Field{index: [where: "oban_job_id IS NOT NULL"]} = Correlation.fetch(:oban_job_id)
    end
  end

  describe "normalise!/1" do
    test "derives a label from the field name when none is given" do
      assert [%Field{label: "Account"}] = Correlation.normalise!(account_id: [type: :binary_id])
      assert [%Field{label: "Run"}] = Correlation.normalise!(run_id: [type: :binary_id])
    end

    test "defaults column_type to the field type" do
      assert [%Field{column_type: :string}] = Correlation.normalise!(tenant: [type: :string])
    end

    test "rejects a field with no type" do
      assert_raise ArgumentError, ~r/missing :type/, fn ->
        Correlation.normalise!(account_id: [label: "Account"])
      end
    end

    test "rejects a foreign key, because a trace must outlive what it describes" do
      assert_raise ArgumentError, ~r/never take foreign keys/, fn ->
        Correlation.normalise!(account_id: [type: :binary_id, references: :accounts])
      end
    end

    test "rejects a malformed declaration" do
      assert_raise ArgumentError, fn -> Correlation.normalise!([:account_id]) end
    end
  end

  describe "validate_opts/1" do
    test "accepts declared fields" do
      assert {:ok, _} = Correlation.validate_opts(account_id: "a", run_id: "r")
    end

    test "names the typo instead of silently dropping it" do
      assert {:error, {:unknown_correlation_fields, [:acount_id]}} =
               Correlation.validate_opts(acount_id: "a", run_id: "r")
    end

    test "accepts an empty list" do
      assert {:ok, []} = Correlation.validate_opts([])
    end
  end

  describe "filterable/0" do
    test "returns only the fields that opted in" do
      assert Enum.map(Correlation.filterable(), & &1.name) ==
               [:account_id, :conversation_id, :project_id, :run_id, :oban_job_id]
    end
  end
end

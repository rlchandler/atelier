defmodule Atelier.CorrelationAmbientTest do
  @moduledoc """
  Correlation the process carries: recorded only where the work actually
  runs, refused for a field nobody declared, and restorable around a block.
  """

  use ExUnit.Case, async: false

  alias Atelier.Correlation
  alias Atelier.Correlation.Ambient

  defmodule Links do
    @behaviour Atelier.Correlation.Links
    def href(:oban_job_id, id), do: "/jobs/#{id}"
    def href(_field, _value), do: nil
  end

  setup do
    previous = Application.get_env(:atelier, :correlation)
    previous_links = Application.get_env(:atelier, :correlation_links)

    Application.put_env(:atelier, :correlation,
      conversation_id: [type: :binary_id, filter: true],
      oban_job_id: [type: :integer, column_type: :bigint, label: "Job", filter: true]
    )

    Application.put_env(:atelier, :correlation_links, Links)

    on_exit(fn ->
      Ambient.clear()
      Application.put_env(:atelier, :correlation, previous)
      Application.put_env(:atelier, :correlation_links, previous_links)
    end)

    Ambient.clear()
    :ok
  end

  test "nothing ambient means no link, rather than a guess" do
    assert Ambient.get() == []
    assert Ambient.get(:oban_job_id) == nil
  end

  test "stores declared fields and refuses undeclared ones" do
    assert :ok = Ambient.put(oban_job_id: 42)
    assert Ambient.get(:oban_job_id) == 42

    assert {:error, {:unknown_correlation_fields, [:pizza]}} = Ambient.put(pizza: 1)
    assert Ambient.get() == [oban_job_id: 42]
  end

  test "is process-scoped, so work handed to another process inherits nothing" do
    :ok = Ambient.put(oban_job_id: 42)

    assert Task.await(Task.async(fn -> Ambient.get(:oban_job_id) end)) == nil
    assert Ambient.get(:oban_job_id) == 42
  end

  test "with/2 scopes the fields and restores what was there" do
    :ok = Ambient.put(oban_job_id: 42)

    assert Ambient.with([oban_job_id: 7], fn -> Ambient.get(:oban_job_id) end) == 7
    assert Ambient.get(:oban_job_id) == 42

    Ambient.clear()
    assert Ambient.with([oban_job_id: 7], fn -> Ambient.get(:oban_job_id) end) == 7
    assert Ambient.get(:oban_job_id) == nil
  end

  describe "links" do
    test "a value leads where the host says, and nowhere when it does not" do
      assert Correlation.href(:oban_job_id, 42) == "/jobs/42"
      assert Correlation.href(:conversation_id, "abc") == nil
      assert Correlation.href(:oban_job_id, nil) == nil
    end

    test "an undeclared field is never asked about" do
      assert Correlation.href(:pizza, 1) == nil
    end

    test "no host module means nothing is a link" do
      Application.delete_env(:atelier, :correlation_links)
      assert Correlation.href(:oban_job_id, 42) == nil
    end
  end
end

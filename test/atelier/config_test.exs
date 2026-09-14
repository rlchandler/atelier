defmodule Atelier.ConfigTest do
  # Mutates application env, so not async.
  use ExUnit.Case, async: false

  alias Atelier.Config

  # Restore by deleting when the key was absent — putting `nil` back leaves the
  # key present-and-nil, which defeats every default and makes the next test lie.
  defp with_env(key, value, fun) do
    case Application.fetch_env(:atelier, key) do
      {:ok, original} ->
        Application.put_env(:atelier, key, value)
        try do: fun.(), after: Application.put_env(:atelier, key, original)

      :error ->
        Application.put_env(:atelier, key, value)
        try do: fun.(), after: Application.delete_env(:atelier, key)
    end
  end

  defp without_env(key, fun) do
    case Application.fetch_env(:atelier, key) do
      {:ok, original} ->
        Application.delete_env(:atelier, key)
        try do: fun.(), after: Application.put_env(:atelier, key, original)

      :error ->
        fun.()
    end
  end

  describe "wiring" do
    test "resolves what the host configured" do
      assert Config.repo!() == Atelier.TestRepo
      assert Config.pubsub!() == Atelier.TestPubSub

      # `:llm` is an override now, so nil is the ordinary answer and asking
      # must not raise the way a missing repo does.
      assert Config.llm() == Atelier.TestLLM
    end

    test "raises naming the missing key rather than failing obscurely later" do
      without_env(:repo, fn ->
        assert_raise ArgumentError, ~r/missing required configuration: :repo/, fn ->
          Config.repo!()
        end
      end)
    end
  end

  describe "policy thresholds" do
    test "ship the documented defaults" do
      assert Config.quarantine_flips() == 3
      assert Config.quarantine_max_age_days() == 30
      assert Config.cassette_cadence() == :weekly
      assert Config.budget_cap() == nil
    end

    test "are overridable, because a constant here is wrong for someone else" do
      with_env(:quarantine_flips, 7, fn -> assert Config.quarantine_flips() == 7 end)
      assert Config.quarantine_flips() == 3
    end

    test "an explicit budget cap is honoured" do
      with_env(:budget_cap, 12.5, fn -> assert Config.budget_cap() == 12.5 end)
    end

    test "settings/0 reports every threshold" do
      assert Keyword.keys(Config.settings()) == [
               :quarantine_flips,
               :quarantine_max_age_days,
               :cassette_cadence,
               :budget_cap,
               :capture,
               :sample_rate,
               :redact,
               :retention_days,
               :only_kinds,
               :only_correlation,
               :collector_high_water
             ]
    end
  end
end

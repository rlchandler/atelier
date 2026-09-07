defmodule Atelier.Chains.Diff do
  @moduledoc """
  What changes between two arrangements of a chain, for a reviewer.

  The same idea as `Atelier.Definition.Diff`, for steps: only what moved is
  reported, in words — "step added: Cost Estimator", "Run Plan moved from 3
  to 4", "Terraform Generator: pin v2 → v3" — because a reviewer approving a
  chain is approving an order and a set of hand-offs, and two lists of maps
  do not show either.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Chains.Steps

  @doc """
  Compare `base` steps against `candidate` steps. `base` may be nil for a
  chain's first publish, where every step is new.

      %{
        "identical" => false,
        "changed" => ["step added: Cost Estimator", ...],
        "from" => [...base steps...],
        "to" => [...candidate steps...]
      }
  """
  @spec compare([map()] | nil, [map()]) :: map()
  def compare(nil, candidate) do
    %{
      "identical" => false,
      "changed" => Enum.map(candidate, &"step added: #{label(&1)}"),
      "from" => [],
      "to" => candidate
    }
  end

  def compare(base, candidate) do
    base_by = Map.new(base, &{&1["agent_key"], &1})
    cand_by = Map.new(candidate, &{&1["agent_key"], &1})

    added = for step <- candidate, not Map.has_key?(base_by, step["agent_key"]), do: step
    removed = for step <- base, not Map.has_key?(cand_by, step["agent_key"]), do: step

    kept = for step <- candidate, old = base_by[step["agent_key"]], old != nil, do: {old, step}

    changed =
      Enum.map(added, &"step added: #{label(&1)}") ++
        Enum.map(removed, &"step removed: #{label(&1)}") ++
        moved(base, candidate, kept) ++
        Enum.flat_map(kept, fn {old, new} -> settings_changes(old, new) end)

    %{"identical" => changed == [], "changed" => changed, "from" => base, "to" => candidate}
  end

  # Order is compared on the steps both sides have, so adding a step at the
  # front does not report every other step as moved.
  defp moved(base, candidate, kept) do
    keys = MapSet.new(kept, fn {_old, new} -> new["agent_key"] end)
    before = base |> Enum.map(& &1["agent_key"]) |> Enum.filter(&MapSet.member?(keys, &1))
    after_ = candidate |> Enum.map(& &1["agent_key"]) |> Enum.filter(&MapSet.member?(keys, &1))

    if before == after_ do
      []
    else
      ["steps reordered: " <> Enum.map_join(candidate, " → ", &label/1)]
    end
  end

  defp settings_changes(old, new) do
    name = label(new)

    pin =
      if old["agent_version"] != new["agent_version"],
        do: ["#{name}: pin #{pin(old)} → #{pin(new)}"],
        else: []

    renamed =
      if old["name"] != new["name"], do: ["#{label(old)} renamed to #{new["name"]}"], else: []

    settings =
      Enum.flat_map(Steps.settings(), fn key ->
        if old[key] != new[key],
          do: ["#{name}: #{key} #{show(old[key])} → #{show(new[key])}"],
          else: []
      end)

    renamed ++ pin ++ settings
  end

  defp pin(%{"agent_version" => nil}), do: "live"
  defp pin(%{"agent_version" => version}), do: "v#{version}"

  defp show(nil), do: "—"
  defp show(value) when is_binary(value), do: value
  defp show(value) when is_list(value), do: Enum.join(value, ", ")
  defp show(value), do: Jason.encode!(value)

  defp label(step), do: step["name"] || step["agent_key"]
end

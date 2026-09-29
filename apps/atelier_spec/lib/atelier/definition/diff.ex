defmodule Atelier.Definition.Diff do
  @moduledoc """
  Structural comparison of two definitions.

  Structural, not textual. A reviewer approving a change needs to be told "the
  `search_replit_projects` tool was added" and "temperature moved 0.7 → 0.2", not
  handed two blobs and asked to spot the difference. The same output drives the
  draft editor's "what have I actually changed" panel and, later, the review
  surface of a change request — which is the thing that has to be trustworthy,
  because it is what someone approves.

  Every section reports **only what moved**. A diff that lists unchanged fields
  buries the change, and a reviewer who has to hunt is a reviewer who skims.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Definition.ContextVariable

  @doc """
  Compare `base` against `candidate`.

      %{
        "changed" => ["system_prompt", "model.temperature", "tools"],
        "system_prompt" => %{"from" => "…", "to" => "…"},
        "model" => [%{"key" => "temperature", "from" => 0.7, "to" => 0.2}],
        "tools" => %{"added" => ["run_infracost"], "removed" => []},
        "context_variables" => %{
          "added" => ["workdir"],
          "removed" => [],
          "changed" => [],
          # The same variables in full, so a reviewer reads what one *is*
          # rather than only that its name appeared.
          "variables" => [%{"name" => "workdir", "change" => "added", "from" => nil, "to" => %{…}}]
        },
        ...
      }

  `changed` is the summary line; the rest is the detail behind it.
  """
  @spec compare(Definition.t(), Definition.t()) :: map()
  # A candidate with nothing before it — an authored agent's first publish —
  # diffs against an empty definition, so the review reads the whole prompt as
  # added rather than "nothing to compare".
  def compare(nil, %Definition{} = candidate),
    do: compare(%Definition{agent_key: candidate.agent_key}, candidate)

  def compare(%Definition{} = base, %Definition{} = candidate) do
    sections = [
      {"system_prompt", diff_text(base.system_prompt, candidate.system_prompt)},
      {"model", diff_map(base.model, candidate.model)},
      {"fallback_models",
       diff_list(labels(base.fallback_models), labels(candidate.fallback_models))},
      {"tools", diff_list(base.tools, candidate.tools)},
      {"context_variables", diff_variables(base.context_variables, candidate.context_variables)},
      {"middleware", diff_list(modules(base.middleware), modules(candidate.middleware))},
      {"output_schema", diff_term(base.output_schema, candidate.output_schema)},
      {"subagents", diff_list(names(base.subagents), names(candidate.subagents))}
    ]

    present = Enum.reject(sections, fn {_key, value} -> is_nil(value) end)

    present
    |> Map.new()
    |> Map.put("changed", changed_labels(present))
    |> Map.put("identical", present == [])
  end

  @doc "Whether two definitions differ at all, by content hash."
  @spec changed?(Definition.t(), Definition.t()) :: boolean()
  def changed?(%Definition{} = base, %Definition{} = candidate) do
    Definition.content_hash(base) != Definition.content_hash(candidate)
  end

  # ---------------------------------------------------------------------------

  defp diff_text(same, same), do: nil
  defp diff_text(from, to), do: %{"from" => from, "to" => to}

  defp diff_term(same, same), do: nil
  defp diff_term(from, to), do: %{"from" => from, "to" => to}

  defp diff_map(base, candidate) do
    keys = base |> Map.keys() |> Enum.concat(Map.keys(candidate)) |> Enum.uniq() |> Enum.sort()

    changes =
      for key <- keys,
          Map.get(base, key) != Map.get(candidate, key),
          do: %{"key" => key, "from" => Map.get(base, key), "to" => Map.get(candidate, key)}

    if changes == [], do: nil, else: changes
  end

  # Order matters for tools and middleware, so a reorder is a change — but it is
  # reported as such rather than as an unhelpful "everything was replaced".
  defp diff_list(base, candidate) do
    added = candidate -- base
    removed = base -- candidate
    reordered? = added == [] and removed == [] and base != candidate

    cond do
      added == [] and removed == [] and not reordered? -> nil
      reordered? -> %{"added" => [], "removed" => [], "reordered" => true, "order" => candidate}
      true -> %{"added" => added, "removed" => removed, "reordered" => false}
    end
  end

  defp diff_variables(base, candidate) do
    base_by_name = Map.new(base, &{&1.name, &1})
    candidate_by_name = Map.new(candidate, &{&1.name, &1})

    added = Map.keys(candidate_by_name) -- Map.keys(base_by_name)
    removed = Map.keys(base_by_name) -- Map.keys(candidate_by_name)

    changed =
      for name <- Map.keys(base_by_name) -- removed,
          base_by_name[name] != candidate_by_name[name],
          do: name

    if added == [] and removed == [] and changed == [] do
      nil
    else
      %{
        "added" => Enum.sort(added),
        "removed" => Enum.sort(removed),
        "changed" => Enum.sort(changed),
        "variables" => variable_details(added, removed, changed, base_by_name, candidate_by_name)
      }
    end
  end

  # A name alone says a variable moved; a reviewer approving one needs to read
  # what it is — its description, whether it is required, what fills it.
  defp variable_details(added, removed, changed, base_by_name, candidate_by_name) do
    detail = fn name, change ->
      %{
        "name" => name,
        "change" => change,
        "from" => base_by_name[name] && ContextVariable.to_map(base_by_name[name]),
        "to" => candidate_by_name[name] && ContextVariable.to_map(candidate_by_name[name])
      }
    end

    Enum.map(Enum.sort(added), &detail.(&1, "added")) ++
      Enum.map(Enum.sort(removed), &detail.(&1, "removed")) ++
      Enum.map(Enum.sort(changed), &detail.(&1, "changed"))
  end

  defp changed_labels(sections) do
    Enum.flat_map(sections, fn
      {"model", changes} when is_list(changes) -> Enum.map(changes, &"model.#{&1["key"]}")
      {key, _} -> [key]
    end)
  end

  defp labels(models), do: Enum.map(models, &"#{&1["provider"]}/#{&1["model"]}")
  defp modules(middleware), do: Enum.map(middleware, & &1["module"])
  defp names(subagents), do: Enum.map(subagents, &(&1["key"] || &1["name"]))
end

defmodule Atelier.Assistant.Surfaces.Chain do
  @moduledoc """
  A chain: its live steps, its draft, and the edits that go into the draft.

  Every tool here writes to the chain's draft — opening one from the live
  version if none is open — and none of them publishes. Shipping a chain is
  a change request somebody else approves, the same as an agent.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Chains
  alias Atelier.Chains.Steps

  @impl true
  def name, do: "a chain's page"

  @impl true
  def context(assigns) do
    Context.block("The chain", assigns[:key]) <>
      steps_block("Steps of the live version", assigns[:version]) <>
      steps_block("Steps of the open draft (what the tools edit)", assigns[:draft]) <>
      Context.block(
        "Step data keys",
        "handoff (chain-level: last_message | accumulate), gate (approval), verify (a name the host checks), repair ({max, step}), context (variable names the host supplies). agent_version pins a version; null follows live."
      ) <>
      Context.block(
        "How a change ships",
        "Edits land in the draft. The person opens a change request from the page and somebody else approves it. Nothing here publishes."
      )
  end

  defp steps_block(title, nil), do: Context.block(title, nil)

  defp steps_block(title, version) do
    Context.block(
      title <> " (position · agent · pinned version · data)",
      Enum.map(
        version.steps,
        &"#{&1["position"]} · #{&1["agent_key"]} · #{&1["agent_version"] || "live"} · #{Context.json(Map.drop(&1, ["position", "agent_key", "agent_version"]))}"
      )
    )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "reorder_steps",
        "Put the draft's steps in the order of `names` (agent keys, all of them).",
        %{
          "type" => "object",
          "properties" => %{"names" => %{"type" => "array", "items" => %{"type" => "string"}}},
          "required" => ["names"]
        },
        :write,
        fn args, env -> edit(env, &reorder(&1, List.wrap(args["names"])), "reordered") end
      ),
      Surface.tool(
        "add_step",
        "Append a step to the draft for `agent_key`, named `name` (optional).",
        %{
          "type" => "object",
          "properties" => %{"agent_key" => %{"type" => "string"}, "name" => %{"type" => "string"}},
          "required" => ["agent_key"]
        },
        :write,
        fn args, env -> edit(env, &Steps.add(&1, args["agent_key"], args["name"]), "added") end
      ),
      Surface.tool(
        "remove_step",
        "Remove the draft's step for `agent_key`.",
        ["agent_key"],
        :write,
        fn args, env -> edit(env, &remove(&1, args["agent_key"]), "removed") end
      ),
      Surface.tool(
        "set_step_data",
        "Merge `data` (an object of step data keys, or agent_version) over the draft's step for `agent_key`.",
        %{
          "type" => "object",
          "properties" => %{"agent_key" => %{"type" => "string"}, "data" => %{"type" => "object"}},
          "required" => ["agent_key", "data"]
        },
        :write,
        fn args, env ->
          edit(env, &set_data(&1, args["agent_key"], args["data"] || %{}), "changed")
        end
      )
    ]
  end

  defp edit(env, change, verb) do
    with %{} = chain <- env.assigns[:chain] || {:error, "no chain"},
         {:ok, draft} <- Chains.open_draft(chain, env[:actor]),
         {:ok, steps} <- change.(draft.steps),
         {:ok, _draft} <- Chains.save_draft(draft, steps, env[:actor]) do
      {:ok, "#{verb} in the draft — open a change request to ship it", reload: true}
    else
      {:error, why} when is_binary(why) -> {:error, why}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, errors(changeset)}
      {:error, why} -> {:error, inspect(why)}
    end
  end

  defp reorder(steps, names) do
    by_key = Map.new(steps, &{&1["agent_key"], &1})

    cond do
      Enum.sort(names) != Enum.sort(Map.keys(by_key)) ->
        {:error, "names must be every step's agent key, once each"}

      true ->
        {:ok, names |> Enum.map(&by_key[&1]) |> Steps.renumber()}
    end
  end

  defp remove(steps, agent_key) do
    case Enum.find(steps, &(&1["agent_key"] == agent_key)) do
      nil -> {:error, "no step for #{agent_key}"}
      step -> {:ok, Steps.remove(steps, step["position"])}
    end
  end

  defp set_data(steps, agent_key, data) do
    if Enum.any?(steps, &(&1["agent_key"] == agent_key)) do
      {:ok,
       Enum.map(steps, fn step ->
         if step["agent_key"] == agent_key, do: Map.merge(step, data), else: step
       end)}
    else
      {:error, "no step for #{agent_key}"}
    end
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field}: #{Enum.join(messages, ", ")}" end)
  end
end

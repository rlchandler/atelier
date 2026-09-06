defmodule Atelier.Assistant.Surfaces.Chain do
  @moduledoc """
  A chain: its steps, their data, and a proposed new version.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "a chain's page"

  @impl true
  def context(assigns) do
    version = assigns[:version]

    Context.block("The chain", assigns[:key]) <>
      Context.block(
        "Steps of the live version, in order (position · agent · pinned version · data)",
        version &&
          Enum.map(
            version.steps,
            &"#{&1["position"]} · #{&1["agent_key"]} · #{&1["agent_version"] || "live"} · #{Context.json(Map.drop(&1, ["position", "agent_key", "agent_version"]))}"
          )
      ) <>
      Context.block(
        "Step data keys",
        "handoff (chain-level: last_message | accumulate), gate (approval), verify (a name the host checks), repair ({max, step}), context (variable names the host supplies)."
      )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "propose_reorder",
        "A new draft chain version with the steps in the order of `names` (agent keys).",
        %{
          "type" => "object",
          "properties" => %{"names" => %{"type" => "array", "items" => %{"type" => "string"}}},
          "required" => ["names"]
        },
        :write,
        fn args, env -> reorder(List.wrap(args["names"]), env) end
      ),
      Surface.tool(
        "set_step_data",
        "A new draft chain version where the step for `agent_key` carries `data` (an object of step data keys) merged over what it has.",
        %{
          "type" => "object",
          "properties" => %{"agent_key" => %{"type" => "string"}, "data" => %{"type" => "object"}},
          "required" => ["agent_key", "data"]
        },
        :write,
        fn args, env -> set_data(args, env) end
      )
    ]
  end

  defp reorder(names, env) do
    case env.assigns[:chain] do
      nil ->
        {:error, "no chain"}

      chain ->
        case Atelier.Chains.reorder(chain, names, actor: env[:actor]) do
          {:ok, version} -> {:ok, "reordered as chain version #{version.version}", reload: true}
          {:error, why} -> {:error, inspect(why)}
        end
    end
  end

  defp set_data(args, env) do
    with %{} = chain <- env.assigns[:chain] || {:error, "no chain"},
         %{} = version <- env.assigns[:version] || {:error, "no live version"},
         true <-
           Enum.any?(version.steps, &(&1["agent_key"] == args["agent_key"])) ||
             {:error, "no step for #{args["agent_key"]}"} do
      steps =
        Enum.map(version.steps, fn step ->
          if step["agent_key"] == args["agent_key"],
            do: Map.merge(step, args["data"] || %{}),
            else: step
        end)

      case Atelier.Chains.create_version(chain, steps, actor: env[:actor]) do
        {:ok, new_version} ->
          {:ok,
           "chain version #{new_version.version} carries the change; it is not live until activated",
           reload: true}

        {:error, why} ->
          {:error, inspect(why)}
      end
    end
  end
end

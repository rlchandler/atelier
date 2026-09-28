defmodule Atelier.Assistant.Surfaces.Composition do
  @moduledoc """
  A composition: its live arrangement, its draft, and the edits that go into
  the draft.

  Every tool here writes to the draft — opening one from the live version if
  none is open — and none of them publishes. Shipping a composition is a change
  request somebody else approves, the same as an agent.

  The edits are the pattern's own operations rather than a fixed list of chain
  moves, so a composition of any pattern gets the same four verbs and the
  pattern decides what each one means for its shape.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Compositions

  @impl true
  def name, do: "a composition's page"

  @impl true
  def context(assigns) do
    Context.block("The composition", assigns[:key]) <>
      Context.block("Pattern", assigns[:composition] && assigns[:composition].pattern) <>
      nodes_block("Nodes of the live version", assigns[:version]) <>
      nodes_block("Nodes of the open draft (what the tools edit)", assigns[:draft]) <>
      Context.block(
        "Node data keys",
        "label (what a person reads; the id is the identity and does not change), " <>
          "handoff (last_message | accumulate), gate (approval), verify (a name the host " <>
          "checks), repair ({max}), context (variable names the host supplies). " <>
          "agent_version pins a version; null with follow_live follows the agent's live one."
      ) <>
      Context.block(
        "How a change ships",
        "Edits land in the draft. The person opens a change request from the page and " <>
          "somebody else approves it. Nothing here publishes."
      )
  end

  defp nodes_block(title, nil), do: Context.block(title, nil)

  defp nodes_block(title, version) do
    Context.block(
      title <> " (position · id · agent · pinned version · data)",
      version
      |> Compositions.authored()
      |> Enum.with_index(1)
      |> Enum.map(fn {node, position} ->
        "#{position} · #{node["id"]} · #{node["agent_key"]} · " <>
          "#{node["agent_version"] || "live"} · " <>
          Context.json(Map.drop(node, ["id", "agent_key", "agent_version"]))
      end)
    )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "add_node",
        "Append a node to the draft for `agent_key`, labelled `label` (optional).",
        %{
          "type" => "object",
          "properties" => %{
            "agent_key" => %{"type" => "string"},
            "label" => %{"type" => "string"}
          },
          "required" => ["agent_key"]
        },
        :write,
        fn args, env ->
          edit(env, :add, %{"agent_key" => args["agent_key"], "label" => args["label"]}, "added")
        end
      ),
      Surface.tool(
        "remove_node",
        "Remove the draft's node at `position`, counting from 1.",
        %{
          "type" => "object",
          "properties" => %{"position" => %{"type" => "integer"}},
          "required" => ["position"]
        },
        :write,
        fn args, env -> edit(env, :remove, %{"position" => args["position"]}, "removed") end
      ),
      Surface.tool(
        "move_node",
        "Move the draft's node at `position` one place `direction` (up or down).",
        %{
          "type" => "object",
          "properties" => %{
            "position" => %{"type" => "integer"},
            "direction" => %{"type" => "string", "enum" => ["up", "down"]}
          },
          "required" => ["position", "direction"]
        },
        :write,
        fn args, env ->
          edit(
            env,
            :move,
            %{
              "position" => args["position"],
              "direction" => if(args["direction"] == "up", do: :up, else: :down)
            },
            "moved"
          )
        end
      ),
      Surface.tool(
        "set_node_settings",
        "Set the draft node at `position` from `settings` — the same keys the settings " <>
          "dialog sends: label, pin, handoff, gate, verify, repair_max, context.",
        %{
          "type" => "object",
          "properties" => %{
            "position" => %{"type" => "integer"},
            "settings" => %{"type" => "object"}
          },
          "required" => ["position", "settings"]
        },
        :write,
        fn args, env ->
          settings = Map.new(args["settings"] || %{}, fn {k, v} -> {to_string(k), v} end)
          edit(env, :settings, Map.put(settings, "position", args["position"]), "changed")
        end
      )
    ]
  end

  defp edit(env, operation, params, verb) do
    with %{} = composition <- env.assigns[:composition] || {:error, "no composition"},
         {:ok, draft} <- Compositions.open_draft(composition, env[:actor]),
         authored = Compositions.authored(draft),
         edited = Compositions.edit(draft.pattern, authored, operation, params),
         {:ok, _draft} <- Compositions.save_draft(draft, edited, env[:actor]) do
      {:ok, "#{verb} in the draft — open a change request to ship it", reload: true}
    else
      {:error, {:illegal_topology, problems}} -> {:error, Enum.join(problems, "; ")}
      {:error, why} when is_binary(why) -> {:error, why}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, Atelier.Errors.sentence(changeset)}
      {:error, why} -> {:error, inspect(why)}
    end
  end
end

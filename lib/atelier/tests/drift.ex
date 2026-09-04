defmodule Atelier.Tests.Drift do
  @moduledoc """
  What the repository believes against what this environment runs.

  Two copies of the same thing will diverge; the question is only whether anyone
  can see it. This compares the committed export against the live definitions and
  reports each agent as identical, differing, or present on only one side.

  Reported, never reconciled automatically. Which side is right is a judgement —
  the repository may be behind because somebody published, or ahead because
  somebody exported a change that has not shipped — and a tool that guessed would
  be wrong exactly when it mattered.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Export

  @default_path "priv/agent_definitions"

  @doc "Every agent, with how the committed file compares to what is live."
  @spec compare(keyword()) :: [map()]
  def compare(opts \\ []) do
    path = Keyword.get(opts, :path, @default_path)

    exported = exported_definitions(path)
    live = live_definitions()

    (Map.keys(exported) ++ Map.keys(live))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn key ->
      %{
        agent_key: key,
        exported_hash: exported[key],
        live_hash: live[key],
        state: state(exported[key], live[key])
      }
    end)
  end

  @doc "Just the agents that differ — the ones worth a change request."
  @spec drifted(keyword()) :: [map()]
  def drifted(opts \\ []), do: Enum.filter(compare(opts), &(&1.state != "identical"))

  defp state(nil, nil), do: "absent"
  defp state(nil, _live), do: "only_live"
  defp state(_exported, nil), do: "only_exported"
  defp state(same, same), do: "identical"
  defp state(_exported, _live), do: "differs"

  defp exported_definitions(path) do
    for file <- Path.wildcard(Path.join(path, "*.json")),
        not String.ends_with?(file, ".cases.json"),
        {:ok, decoded} <- [Export.decode(File.read!(file))],
        payload = decoded["definition"],
        is_map(payload),
        {:ok, definition} <- [Definition.from_map(payload)],
        into: %{} do
      {definition.agent_key, Definition.content_hash(definition)}
    end
  end

  defp live_definitions do
    for agent <- Definitions.list_agents(),
        {:ok, _definition, version} <- [Definitions.active_definition(agent.key)],
        into: %{} do
      {agent.key, version.content_hash}
    end
  end
end

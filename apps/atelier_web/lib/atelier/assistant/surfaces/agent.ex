defmodule Atelier.Assistant.Surfaces.Agent do
  @moduledoc """
  An agent's page and its versions: read-only. What the agent does, what
  changed between versions, which tools it can call.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface

  @impl true
  def name, do: "an agent's page"

  @impl true
  def context(assigns) do
    versions = assigns[:versions] || []

    Context.block("The agent", "#{assigns[:key]}") <>
      Context.block("The definition on screen", Context.definition(assigns[:definition])) <>
      Context.block(
        "Versions (number · status · origin)",
        Enum.map(versions, &"v#{&1.version} · #{&1.status} · #{&1.origin}")
      )
  end

  @impl true
  def tools(_assigns) do
    [
      Surface.tool(
        "read_version",
        "A version's definition, by `number`.",
        ["number"],
        :read,
        fn args, env -> read(args["number"], env) end
      ),
      Surface.tool(
        "compare_versions",
        "What changed from version `a` to version `b`.",
        ["a", "b"],
        :read,
        fn args, env -> compare(args, env) end
      )
    ]
  end

  defp version(env, number) do
    with %{} = agent <- env.assigns[:agent],
         {n, _} <- Integer.parse(to_string(number)) do
      Atelier.Definitions.get_version(agent.key, n)
    else
      _ -> nil
    end
  end

  defp read(number, env) do
    case version(env, number) do
      nil ->
        {:error, "no version #{number}"}

      version ->
        with {:ok, definition} <- Atelier.Definition.from_map(version.definition),
             do: {:ok, Context.definition(definition)}
    end
  end

  defp compare(args, env) do
    with %{} = a <- version(env, args["a"]) || {:error, "no version #{args["a"]}"},
         %{} = b <- version(env, args["b"]) || {:error, "no version #{args["b"]}"},
         {:ok, da} <- Atelier.Definition.from_map(a.definition),
         {:ok, db} <- Atelier.Definition.from_map(b.definition) do
      {:ok, Context.json(Atelier.Definition.Diff.compare(da, db))}
    end
  end
end

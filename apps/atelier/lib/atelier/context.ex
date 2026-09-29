defmodule Atelier.Context do
  @moduledoc """
  Whether a definition's declared context variables can be filled where it runs.

  `Atelier.Request` answers this for one *request*, against one fixture, at
  the moment of asking. This answers it for a *definition*, against the call site
  it will run at, before anybody publishes — which is the only point where the
  answer is still cheap.

  ## What counts as unsatisfiable

  A variable is unsatisfiable when all three hold:

    * it is **required** — an optional one renders blank by design,
    * it has **no default** — a default is a value, and a variable that falls
      back to one is filled,
    * its name is **not offered** by the call site.

  All three, because any one of them alone is fine and only the combination is
  guaranteed to blank. This is the strongest claim that can be made without
  running anything: it is not "might be missing", it is "cannot be supplied".

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Definition

  @doc """
  The names of `definition`'s context variables that its call site cannot supply.

  Empty when there is nothing wrong, when no registry is configured, or when the
  registry says `:unknown` for this agent — see
  `Atelier.Context.Registry` on why an undeclared agent is not blocked.
  """
  @spec unsatisfiable(Definition.t()) :: [String.t()]
  def unsatisfiable(%Definition{} = definition) do
    case available(definition.agent_key) do
      :unknown ->
        []

      names ->
        definition.context_variables
        |> Enum.filter(&(&1.required and is_nil(&1.default) and &1.name not in names))
        |> Enum.map(& &1.name)
        |> Enum.sort()
    end
  end

  @doc """
  Variables a definition's middleware config refers to that it does not declare.

  A middleware option may be `"{{name}}"`, filled at build time from the
  agent's context. A name the definition does not declare is never filled —
  the runtime only substitutes declared variables — so the option reaches the
  middleware as four characters and a word. Knowable at publish time, so
  refused there.
  """
  @spec undeclared_placeholders(Definition.t()) :: [String.t()]
  def undeclared_placeholders(%Definition{} = definition) do
    declared = MapSet.new(definition.context_variables, & &1.name)

    definition.middleware
    |> List.wrap()
    |> Enum.flat_map(&placeholders_in(Map.get(&1, "config") || Map.get(&1, :config) || %{}))
    |> Enum.reject(&MapSet.member?(declared, &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp placeholders_in(config) when is_map(config) do
    config
    |> Map.values()
    |> Enum.flat_map(fn
      value when is_binary(value) ->
        ~r/\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}/
        |> Regex.scan(value)
        |> Enum.map(fn [_, name] -> name end)

      value when is_map(value) ->
        placeholders_in(value)

      _other ->
        []
    end)
  end

  defp placeholders_in(_config), do: []

  @doc """
  What the call site for `agent_key` supplies, or `:unknown`.

  `:unknown` when no registry is configured, so the check is inert until a host
  opts in rather than blocking every publish the moment the library upgrades.
  """
  @spec available(String.t() | nil) :: [String.t()] | :unknown
  def available(nil), do: :unknown

  def available(agent_key) when is_binary(agent_key) do
    case Config.context_registry() do
      nil -> :unknown
      registry -> registry.available(agent_key)
    end
  end
end

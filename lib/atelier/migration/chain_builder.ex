defmodule Atelier.Migration.ChainBuilder do
  @moduledoc """
  Write a chain out in a migration, without assembling the map by hand.

      defmodule MyApp.Repo.Migrations.ImportInfraBuild do
        use Ecto.Migration

        alias Atelier.Migration
        alias Atelier.Migration.ChainBuilder

        def up do
          infra_build =
            ChainBuilder.new()
            |> ChainBuilder.key("infra_build")
            |> ChainBuilder.name("Infrastructure build")
            |> ChainBuilder.add_step(name: "Generate List", agent_key: "infra_build:generate")
            |> ChainBuilder.add_step(name: "Run Plan", agent_key: "infra_build:run-plan",
                 gate: :approval, verify: "plan")
            |> ChainBuilder.build()

          Migration.import_chains([infra_build])
        end

        def down, do: Migration.remove_chains(["infra_build"])
      end

  ## When you would use this

  Once, when a chain first has to exist in a database nobody has clicked
  through the builder on — a fresh install, or your own initial import. After
  that the chain is the database's: it is edited on the chain's page, proposed
  as a change request, and published by somebody other than its author. Nothing
  here has a second job at runtime.

  It lives under `Atelier.Migration` because that is the only place it is for.
  A chain built anywhere else is a chain that is about to disagree with the one
  production is running.

  ## What it catches

  `build/1` returns the plain map `Atelier.Migration.import_chains/2` takes, so
  passing maps directly is still supported and does the same thing — this front
  door exists because the mistakes the map shape invites are silent ones:

    * an option this build does not know. `verfy: "plan"` in a map is a step
      with no verification and no complaint, found when a build ships something
      nobody checked.
    * two steps with one name, which makes `repair`'s `step:` and every
      verification failure ambiguous about which they mean.
    * a chain with no key, or no steps.

  Both doors run through here, so a map handed straight to `import_chains/2` is
  held to the same checks.

  What it cannot check is whether the agent exists or the verification is
  implemented: that needs a database and a host. `import_chains/2` refuses a
  step naming an agent the database does not have, and the publish gate refuses
  one naming a verification nothing implements.
  """

  defstruct key: nil, name: nil, description: nil, steps: []

  @opaque t :: %__MODULE__{}

  @step_options ~w(name agent_key gate verify repair context handoff agent_version follow_live)a
  @required ~w(name agent_key)a

  # `position` is recomputed from the order steps were added, and arrives on a
  # map this already built. Accepted so a rebuild is not an error, ignored so it
  # cannot disagree with the order.
  @accepted Enum.map(@step_options, &Atom.to_string/1) ++ ["position"]

  @doc "An empty chain."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "The key the chain is known by. Required."
  @spec key(t(), String.t()) :: t()
  def key(%__MODULE__{} = chain, key) when is_binary(key) and key != "",
    do: %{chain | key: key}

  @doc "What it is called. Defaults to the key."
  @spec name(t(), String.t()) :: t()
  def name(%__MODULE__{} = chain, name) when is_binary(name), do: %{chain | name: name}

  @doc "A sentence about it, for the chain's page."
  @spec description(t(), String.t()) :: t()
  def description(%__MODULE__{} = chain, text) when is_binary(text),
    do: %{chain | description: text}

  @doc """
  Append a step.

  `:name` and `:agent_key` are required — the name is what a trace, a gate and
  a verification failure call this step, and the key is the agent that runs it.

  The rest are the settings the runner reads:

    * `:gate` — `:approval` parks the run until a person approves it.
    * `:verify` — the name of a host verification to run after the step.
    * `:repair` — `%{max: n}` to retry this step, or `%{max: n, step: "Name"}`
      to go back to an earlier one.
    * `:context` — the context variables the step's prompt reads.
    * `:handoff` — `:accumulate` (the default) or `:last_message`.
    * `:agent_version` — pin to a version. Defaults to `1`, which is the
      version an import writes.
    * `:follow_live` — `true` to run whatever the agent's live version is
      rather than pinning. A chain that follows live cannot answer "which
      combination did we ship", which is most of why chains version as a unit.

  Takes a keyword list or a map, because `import_chains/2` sends the maps it is
  given through here too.
  """
  @spec add_step(t(), keyword() | map()) :: t()
  def add_step(%__MODULE__{} = chain, attrs) do
    attrs = pairs(attrs)

    validate_known!(attrs)
    validate_required!(attrs)
    validate_gate!(attrs)
    validate_new_name!(chain, get(attrs, "name"))

    step =
      %{
        "position" => length(chain.steps) + 1,
        "name" => get(attrs, "name"),
        "agent_key" => get(attrs, "agent_key"),
        "agent_version" => pin(attrs)
      }
      |> put_present("gate", get(attrs, "gate"))
      |> put_present("verify", get(attrs, "verify"))
      |> put_present("handoff", get(attrs, "handoff"))
      |> put_present("repair", get(attrs, "repair"))
      |> put_present("context", get(attrs, "context"))

    %{chain | steps: chain.steps ++ [step]}
  end

  @doc """
  The chain, as the map `Atelier.Migration.import_chains/2` takes.

  Where the checks that need the whole chain happen, which is why it is a
  separate call rather than something the last `add_step/2` does.
  """
  @spec build(t()) :: map()
  def build(%__MODULE__{key: nil}),
    do: raise(ArgumentError, "this chain has no key — pipe it through key/2")

  def build(%__MODULE__{steps: []} = chain),
    do: raise(ArgumentError, "chain #{inspect(chain.key)} has no steps")

  def build(%__MODULE__{} = chain) do
    %{"key" => chain.key, "name" => chain.name || chain.key, "steps" => chain.steps}
    |> put_present("description", chain.description)
  end

  ## Validation ------------------------------------------------------------------

  defp validate_known!(attrs) do
    case Enum.reject(Enum.map(attrs, &elem(&1, 0)), &(&1 in @accepted)) do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "this step was given options this build does not know: " <>
                "#{Enum.map_join(unknown, ", ", &inspect(String.to_atom(&1)))}. " <>
                "Known ones are #{Enum.map_join(@step_options, ", ", &inspect/1)}."
    end
  end

  defp validate_required!(attrs) do
    missing =
      Enum.reject(@required, fn key ->
        value = get(attrs, Atom.to_string(key))
        is_binary(value) and value != ""
      end)

    if missing != [] do
      raise ArgumentError, "a step needs #{Enum.map_join(missing, " and ", &inspect/1)}"
    end
  end

  defp validate_gate!(attrs) do
    gate = get(attrs, "gate")

    if gate && to_string(gate) != "approval" do
      raise ArgumentError,
            "step #{inspect(get(attrs, "name"))} names a gate this build does not know: " <>
              "#{inspect(gate)}. The only one is :approval."
    end
  end

  defp validate_new_name!(chain, name) do
    if Enum.any?(chain.steps, &(&1["name"] == name)) do
      raise ArgumentError, "this chain already has a step called #{inspect(name)}"
    end
  end

  ## Shapes ----------------------------------------------------------------------

  # Keyword lists are what a migration writes; maps are what `import_chains/2`
  # forwards. Both become string-keyed pairs — no keyword list, because an
  # unrecognised key has to survive long enough for the message above rather
  # than tripping `Keyword.keys/1` on the way, and no `String.to_atom` on
  # arbitrary input.
  defp pairs(attrs) when is_list(attrs) or is_map(attrs),
    do: Enum.map(attrs, fn {k, v} -> {to_string(k), v} end)

  defp get(pairs, key) do
    case List.keyfind(pairs, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  defp given?(pairs, key), do: List.keymember?(pairs, key, 0)

  # An explicit `agent_version: nil` means follow live and has to survive a
  # second pass through here — `build/1`'s output goes back through
  # `import_chains/2`, and a pin that quietly became 1 on the way would be a
  # different chain than the one that was written.
  defp pin(attrs) do
    cond do
      get(attrs, "follow_live") == true -> nil
      given?(attrs, "agent_version") -> get(attrs, "agent_version")
      true -> 1
    end
  end

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, stringify(value))

  defp stringify(value) when is_atom(value) and not is_boolean(value), do: to_string(value)
  defp stringify(%{} = map), do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)
  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(value), do: value
end

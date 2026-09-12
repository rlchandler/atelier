defmodule Atelier.Chain do
  @moduledoc """
  A chain being described, before anything writes it down.

  The shape, not the API: build one through `Atelier.new_chain/2` and
  `Atelier.add_step/4`, the way a definition is built through
  `Atelier.new_definition/1`. Everything an application calls goes through
  `Atelier`.

      Atelier.new_chain("infra_build", name: "Infrastructure build")
      |> Atelier.add_step("Generate List", "infra_build:generate")
      |> Atelier.add_step("Terraform Generator", "infra_build:terraform",
           verify: "terraform", repair: %{max: 3}, context: ["workdir"])
      |> Atelier.add_step("Run Plan", "infra_build:run-plan",
           gate: :approval, verify: "plan")

  The result goes anywhere a chain is taken — `Atelier.Migration.import_chains/2`
  for a migration, `Atelier.create_chain_version/3` for a new version of one
  that already exists.

  ## Why a struct and not a DSL

  A chain is often not written out: it comes from configuration, from another
  environment, or from a list somebody is folding over. Functions over a struct
  build one at runtime; a macro cannot.

      Enum.reduce(steps, Atelier.new_chain("k"), fn s, chain ->
        Atelier.add_step(chain, s.name, s.agent)
      end)

  ## What it checks

  A typo in a step option is the failure this exists to prevent: `%{"verfy" =>
  "plan"}` in a hand-written map is a step with no verification and no
  complaint, found when a build ships something nobody checked. So an unknown
  option raises, and so do a duplicate step name and a chain with no key.

  What it cannot check is whether the agent exists or the verification is
  implemented — that needs a database and a host, and both are checked where
  they are known: `Atelier.Migration.import_chains/2` refuses a step naming an
  agent this database does not have, and the publish gate refuses a step naming
  a verification nothing implements.

  ## Three things called Chain

  This is one being described. `Atelier.Schema.Chain` is the row it becomes.
  `Atelier.Chains` is the context that reads and writes them, and is internal.
  A host names none of them: `Atelier.new_chain/2` returns this, and everything
  that takes it takes it.
  """

  @enforce_keys [:key]
  defstruct [:key, :name, :description, steps: []]

  @type t :: %__MODULE__{
          key: String.t(),
          name: String.t() | nil,
          description: String.t() | nil,
          steps: [map()]
        }

  @step_options ~w(gate verify repair context handoff agent_version follow_live)a

  @doc """
  Start a chain.

  `:name` defaults to the key, and `:description` is optional.
  """
  @spec new(String.t(), keyword()) :: t()
  def new(key, opts \\ []) when is_binary(key) do
    if key == "", do: raise(ArgumentError, "a chain needs a key")

    %__MODULE__{
      key: key,
      name: Keyword.get(opts, :name, key),
      description: Keyword.get(opts, :description)
    }
  end

  @doc """
  Append a step.

  `name` is what the step is called in the chain — what a trace, a gate and a
  verification failure name — and `agent_key` is the agent that runs it.

  Options:

    * `:gate` — `:approval` parks the run until a person approves it.
    * `:verify` — the name of a host verification to run after the step.
    * `:repair` — `%{max: n}` to retry this step, or `%{max: n, step: "Name"}`
      to go back to an earlier one.
    * `:context` — the context variables the step's prompt reads.
    * `:handoff` — `:accumulate` (default) or `:last_message`.
    * `:agent_version` — pin to a version. Defaults to `1`, the version an
      import writes.
    * `:follow_live` — `true` to run whatever the agent's live version is
      instead of pinning. A chain that follows live cannot answer "which
      combination did we ship", which is most of why chains version as a unit.
  """
  @spec step(t(), String.t(), String.t(), keyword()) :: t()
  def step(%__MODULE__{} = chain, name, agent_key, opts \\ [])
      when is_binary(name) and is_binary(agent_key) do
    validate_options!(opts, name)
    ensure_new_name!(chain, name)

    step =
      %{
        "position" => length(chain.steps) + 1,
        "name" => name,
        "agent_key" => agent_key,
        "agent_version" => pin(opts)
      }
      |> put_optional("gate", opts[:gate])
      |> put_optional("verify", opts[:verify])
      |> put_optional("handoff", opts[:handoff])
      |> put_optional("repair", opts[:repair])
      |> put_optional("context", opts[:context])

    %{chain | steps: chain.steps ++ [step]}
  end

  @doc """
  The plain map a chain travels as.

  `Atelier.Migration.import_chains/2` and `Atelier.create_chain_version/3` take
  the struct directly; this is for a host that wants the shape itself — to write
  a bundle by hand, or to compare two chains.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = chain) do
    %{"key" => chain.key, "name" => chain.name, "steps" => chain.steps}
    |> put_optional("description", chain.description)
  end

  @doc "The steps alone, for `Atelier.create_chain_version/3`."
  @spec steps(t()) :: [map()]
  def steps(%__MODULE__{steps: steps}), do: steps

  ## Validation ------------------------------------------------------------------

  defp validate_options!(opts, name) do
    case Keyword.keys(opts) -- @step_options do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "step #{inspect(name)} was given options this build does not know: " <>
                "#{Enum.map_join(unknown, ", ", &inspect/1)}. Known ones are " <>
                "#{Enum.map_join(@step_options, ", ", &inspect/1)}."
    end

    if opts[:gate] && to_string(opts[:gate]) != "approval" do
      raise ArgumentError,
            "step #{inspect(name)} names a gate this build does not know: " <>
              "#{inspect(opts[:gate])}. The only one is :approval."
    end
  end

  # A chain names its steps, and two steps with one name make `repair`'s
  # `step:` and every verification failure ambiguous about which they mean.
  defp ensure_new_name!(chain, name) do
    if Enum.any?(chain.steps, &(&1["name"] == name)) do
      raise ArgumentError, "this chain already has a step called #{inspect(name)}"
    end
  end

  defp pin(opts) do
    cond do
      opts[:follow_live] == true -> nil
      is_integer(opts[:agent_version]) -> opts[:agent_version]
      true -> 1
    end
  end

  defp put_optional(map, _key, nil), do: map
  defp put_optional(map, key, value), do: Map.put(map, key, stringify(value))

  defp stringify(value) when is_atom(value) and not is_boolean(value), do: to_string(value)
  defp stringify(%{} = map), do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)
  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(value), do: value
end

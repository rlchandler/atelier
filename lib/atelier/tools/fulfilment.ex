defmodule Atelier.Tools.Fulfilment do
  @moduledoc """
  Whether the Elixir behind a tool does what the contract says.

  "Is it implemented" used to mean "does a module exist under that name". That
  catches a tool nobody wrote and misses every tool somebody wrote *differently*
  — which is the failure that actually happens, because a contract is edited in
  a browser and the implementation is edited in an editor, on different days, by
  different people.

  ## How it can be checked at all

  The library cannot read the host's code, so it asks. A host's
  `Atelier.Tools.Registry` returns a **declaration**: the argument names the
  implementation reads, and the shape it returns. This compares that to the
  contract.

  That is a comparison of two declarations, and a declaration can lie. What stops
  it is where the declaration lives: in the implementing module, next to the code
  it describes, where the compiler requires it and a reviewer reads it in the
  same diff as the behaviour. Combined with a tool experiment — which invokes the
  real thing and checks the result against the declared output — the two together
  are as close to a guarantee as anything outside a type system gets.

  ## What counts as a breach

  Three things, and the asymmetry is deliberate:

    * an argument the contract **requires** that the implementation does not read
      — the model will send it and nothing will use it,
    * an argument the implementation reads that the contract does not declare —
      the model will never send it, so the tool cannot work,
    * an output shape that disagrees.

  An *optional* contract argument the implementation ignores is not a breach: an
  argument declared for the model's benefit and not yet acted on is a normal
  intermediate state, and failing it would make contract-first authoring
  impossible.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Schema.ToolContract
  alias Atelier.Tools.Output

  @type declaration :: %{optional(:inputs) => [String.t()], optional(:output) => map()} | nil

  @doc """
  Compare a contract to what its implementation declares.

  `nil` means the implementation declares nothing, which is not a pass: a tool
  that will not say what it fulfils has not been checked, and reporting it as
  fulfilled would make the whole check decorative.
  """
  @spec check(ToolContract.t(), declaration()) :: :ok | {:error, [String.t()]}
  def check(%ToolContract{} = contract, declaration) do
    case declaration do
      nil ->
        {:error, ["the implementation does not declare what it fulfils"]}

      declaration ->
        problems =
          argument_problems(contract, declaration) ++ output_problems(contract, declaration)

        if problems == [], do: :ok, else: {:error, problems}
    end
  end

  defp argument_problems(contract, declaration) do
    declared =
      declaration |> fetch(:inputs) |> List.wrap() |> Enum.map(&to_string/1) |> MapSet.new()

    inputs = ToolContract.variables(contract)

    required = inputs |> Enum.filter(& &1.required) |> Enum.map(& &1.name) |> MapSet.new()
    contracted = inputs |> Enum.map(& &1.name) |> MapSet.new()

    unread = MapSet.difference(required, declared)
    undeclared = MapSet.difference(declared, contracted)

    []
    |> add(unread, "the contract requires %{names}, which the implementation does not read")
    |> add(undeclared, "the implementation reads %{names}, which the contract does not offer")
  end

  defp output_problems(contract, declaration) do
    contracted = Output.normalise(contract.output)
    declared = declaration |> fetch(:output) |> Output.normalise()

    cond do
      not Output.declared?(contracted) and not Output.declared?(declared) ->
        []

      not Output.declared?(contracted) ->
        [
          "the implementation returns #{declared.type} and the contract does not say what it returns"
        ]

      contracted.type != declared.type ->
        ["the contract returns #{contracted.type}, the implementation returns #{declared.type}"]

      true ->
        missing =
          contracted.fields
          |> Enum.map(& &1.name)
          |> Enum.reject(&(&1 in Enum.map(declared.fields, fn field -> field.name end)))

        case missing do
          [] ->
            []

          names ->
            [
              "the contract promises #{Enum.join(names, ", ")} in the result, which the implementation does not return"
            ]
        end
    end
  end

  defp add(problems, names, template) do
    case MapSet.to_list(names) do
      [] ->
        problems

      names ->
        problems ++ [String.replace(template, "%{names}", Enum.join(Enum.sort(names), ", "))]
    end
  end

  defp fetch(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, to_string(key))
  defp fetch(_map, _key), do: nil
end

defmodule Atelier.Tools.Output do
  @moduledoc """
  What a tool gives back.

  Contracts described a tool's arguments and said nothing about its result, which
  left the more consequential half undocumented: an agent's behaviour depends far
  more on what comes *back* from a tool than on what went in, and "what does this
  return" was answerable only by reading the implementation.

  Declaring it buys three things. A reviewer can see it. A tool experiment can
  assert against it. And an implementation can be checked against it, which is
  what makes "the contract is fulfilled" a claim with teeth rather than a status
  somebody set.

  An object's `fields` are `Atelier.Tools.Variable`s — the same shape as an
  argument, because "name, type, what it is for" is the same question in the
  other direction.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Tools.Variable

  defstruct type: :string, description: nil, fields: []

  @type t :: %__MODULE__{type: atom(), description: String.t() | nil, fields: [Variable.t()]}

  @types ~w(string integer number boolean object array)a

  @doc "Every type an output may declare."
  @spec types() :: [atom()]
  def types, do: @types

  @doc "Normalise a map, keyword list, or struct into an output."
  @spec normalise(t() | map() | keyword() | nil) :: t()
  def normalise(%__MODULE__{} = output), do: output
  def normalise(nil), do: %__MODULE__{}
  def normalise(attrs) when is_list(attrs), do: attrs |> Map.new() |> normalise()

  def normalise(attrs) when is_map(attrs) do
    %__MODULE__{
      type: attrs |> fetch(:type) |> normalise_type(),
      description: blank_to_nil(fetch(attrs, :description)),
      fields: attrs |> fetch(:fields) |> Variable.normalise_all()
    }
  end

  @doc "The JSON-safe form."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = output) do
    %{
      "type" => to_string(output.type),
      "description" => output.description,
      "fields" => Enum.map(output.fields, &Variable.to_map/1)
    }
  end

  @doc "Whether anything has actually been declared, as opposed to left at its default."
  @spec declared?(t()) :: boolean()
  def declared?(%__MODULE__{description: nil, fields: []}), do: false
  def declared?(%__MODULE__{}), do: true

  @doc """
  Whether `value` looks like what this output describes.

  Deliberately shallow: it checks the type, and for an object that every declared
  field is present. A tool returning *more* than it declared is not a failure —
  the contract is a floor, and treating extra keys as a breach would make every
  additive change a breaking one.
  """
  @spec matches?(t(), term()) :: :ok | {:error, String.t()}
  def matches?(%__MODULE__{type: type} = output, value) do
    cond do
      not type_matches?(type, value) ->
        {:error, "declared #{type}, returned #{describe(value)}"}

      type == :object ->
        missing = Enum.reject(output.fields, &has_key?(value, &1.name))

        case missing do
          [] ->
            :ok

          fields ->
            {:error, "missing declared field(s): #{Enum.map_join(fields, ", ", & &1.name)}"}
        end

      true ->
        :ok
    end
  end

  defp type_matches?(:string, value), do: is_binary(value)
  defp type_matches?(:integer, value), do: is_integer(value)
  defp type_matches?(:number, value), do: is_number(value)
  defp type_matches?(:boolean, value), do: is_boolean(value)
  defp type_matches?(:object, value), do: is_map(value)
  defp type_matches?(:array, value), do: is_list(value)

  defp has_key?(map, name) when is_map(map),
    do: Map.has_key?(map, name) or Map.has_key?(map, safe_atom(name))

  defp has_key?(_value, _name), do: false

  defp safe_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end

  defp describe(value) when is_binary(value), do: "string"
  defp describe(value) when is_integer(value), do: "integer"
  defp describe(value) when is_float(value), do: "number"
  defp describe(value) when is_boolean(value), do: "boolean"
  defp describe(value) when is_map(value), do: "object"
  defp describe(value) when is_list(value), do: "array"
  defp describe(value), do: inspect(value)

  defp fetch(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp normalise_type(nil), do: :string
  defp normalise_type(type) when type in @types, do: type

  defp normalise_type(type) when is_binary(type),
    do: Enum.find(@types, :string, &(to_string(&1) == type))

  defp normalise_type(_other), do: :string
end

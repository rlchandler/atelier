defmodule Atelier.Tools.Variable do
  @moduledoc """
  One argument a tool takes, or one field it returns.

  The same shape does both jobs, because they are the same question asked in two
  directions: what is this called, what type is it, and what is it for.

  ## Why this exists next to `input_schema`

  A contract's `input_schema` is JSON Schema, which is what the model is shown
  and what a request has to carry. It is a poor authoring format — nested,
  order-free, and easy to write invalidly in a textarea — and a worse *review*
  format, because "what does this tool take" is not a question you should have to
  read a schema to answer.

  So arguments are authored as a list of these and the schema is **derived**.
  There is one source of truth and it is the readable one; nothing downstream had
  to change, because `input_schema` still says exactly what it said before.

  A contract whose schema cannot be expressed this way — nested objects, oneOf —
  keeps its schema and declares no variables. That is why `to_schema/1` is only
  applied when there are variables to apply it from.

  Internal. The public API is `Atelier`.
  """

  @enforce_keys [:name]
  defstruct [:name, :description, :default, type: :string, required: false, enum: []]

  @type t :: %__MODULE__{
          name: String.t(),
          description: String.t() | nil,
          default: term(),
          type: atom(),
          required: boolean(),
          enum: [String.t()]
        }

  # The JSON Schema primitives, so a derived schema is valid without translation.
  @types ~w(string integer number boolean object array)a

  @doc "Every type a variable may declare."
  @spec types() :: [atom()]
  def types, do: @types

  @doc "Normalise a list of maps, keyword lists, or structs."
  @spec normalise_all(list() | nil) :: [t()]
  def normalise_all(list) when is_list(list),
    do: list |> Enum.map(&normalise/1) |> Enum.reject(&(&1.name == ""))

  def normalise_all(_other), do: []

  @doc "Normalise one map, keyword list, or struct."
  @spec normalise(t() | map() | keyword()) :: t()
  def normalise(%__MODULE__{} = variable), do: variable
  def normalise(attrs) when is_list(attrs), do: attrs |> Map.new() |> normalise()

  def normalise(attrs) when is_map(attrs) do
    %__MODULE__{
      name: attrs |> fetch(:name) |> to_string() |> String.trim(),
      description: blank_to_nil(fetch(attrs, :description)),
      default: fetch(attrs, :default),
      type: attrs |> fetch(:type) |> normalise_type(),
      required: fetch(attrs, :required) in [true, "true", "on"],
      enum: attrs |> fetch(:enum) |> normalise_enum()
    }
  end

  @doc "The JSON-safe form."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = variable) do
    %{
      "name" => variable.name,
      "description" => variable.description,
      "default" => variable.default,
      "type" => to_string(variable.type),
      "required" => variable.required,
      "enum" => variable.enum
    }
  end

  @doc """
  The JSON Schema a list of variables describes.

  `additionalProperties: false` on purpose: the contract is a closed statement of
  what the tool takes, and an argument nobody declared is a mistake worth
  catching at the boundary rather than inside the implementation.
  """
  @spec to_schema([t()]) :: map()
  def to_schema(variables) when is_list(variables) do
    %{
      "type" => "object",
      "properties" => Map.new(variables, &{&1.name, property(&1)}),
      "required" => variables |> Enum.filter(& &1.required) |> Enum.map(& &1.name),
      "additionalProperties" => false
    }
  end

  @doc """
  Variables recovered from a flat JSON Schema, for contracts authored before
  this existed.

  Flat only. A schema with nesting is left alone rather than flattened into
  something that would round-trip into a different schema than it started as.
  """
  @spec from_schema(map()) :: [t()]
  def from_schema(%{"properties" => properties} = schema) when is_map(properties) do
    required = Map.get(schema, "required", [])

    if Enum.all?(properties, fn {_name, spec} -> flat?(spec) end) do
      properties
      |> Enum.sort_by(fn {name, _} -> name end)
      |> Enum.map(fn {name, spec} ->
        normalise(%{
          "name" => name,
          "type" => Map.get(spec, "type", "string"),
          "description" => Map.get(spec, "description"),
          "enum" => Map.get(spec, "enum", []),
          "default" => Map.get(spec, "default"),
          "required" => name in required
        })
      end)
    else
      []
    end
  end

  def from_schema(_schema), do: []

  defp flat?(spec) when is_map(spec), do: not Map.has_key?(spec, "properties")
  defp flat?(_spec), do: false

  defp property(variable) do
    %{"type" => to_string(variable.type)}
    |> put_unless_nil("description", variable.description)
    |> put_unless_nil("default", variable.default)
    |> put_unless_empty("enum", variable.enum)
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp put_unless_empty(map, _key, []), do: map
  defp put_unless_empty(map, key, value), do: Map.put(map, key, value)

  defp fetch(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp normalise_enum(nil), do: []
  defp normalise_enum(""), do: []
  defp normalise_enum(list) when is_list(list), do: Enum.map(list, &to_string/1)

  defp normalise_enum(raw) when is_binary(raw),
    do:
      raw |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  defp normalise_enum(_other), do: []

  # A closed set, so an unknown type falls back to :string rather than minting an
  # atom from whatever arrived in a form field.
  defp normalise_type(nil), do: :string
  defp normalise_type(type) when type in @types, do: type

  defp normalise_type(type) when is_binary(type),
    do: Enum.find(@types, :string, &(to_string(&1) == type))

  defp normalise_type(_other), do: :string
end

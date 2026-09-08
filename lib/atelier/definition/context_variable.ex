defmodule Atelier.Definition.ContextVariable do
  @moduledoc """
  One declared input to an agent's prompt.

  Declared rather than inferred, because the builder has to be able to answer
  "what can I put in this prompt" before anyone runs it — and because an
  unpopulated required variable should fail review, not surface as a prompt with
  a hole in it during a customer conversation.

  `source` is free text describing where the runtime fills this from. The library
  cannot verify it (only the host knows), so it is documentation for the person
  editing, not a contract.

  Internal. The public API is `Atelier`.
  """

  @enforce_keys [:name]
  defstruct [:name, :description, :source, type: :string, required: false, default: nil]

  @type t :: %__MODULE__{
          name: String.t(),
          description: String.t() | nil,
          source: String.t() | nil,
          type: atom(),
          required: boolean(),
          default: term()
        }

  @doc "Normalise a list of maps, keyword lists, or structs into variables."
  @spec normalise_all(list()) :: [t()]
  def normalise_all(list) when is_list(list), do: Enum.map(list, &normalise/1)
  def normalise_all(nil), do: []

  @doc "Normalise one map, keyword list, or struct into a variable."
  @spec normalise(t() | map() | keyword()) :: t()
  def normalise(%__MODULE__{} = variable), do: variable
  def normalise(attrs) when is_list(attrs), do: attrs |> Map.new() |> normalise()

  def normalise(attrs) when is_map(attrs) do
    %__MODULE__{
      name: to_string(fetch(attrs, :name)),
      description: fetch(attrs, :description),
      source: fetch(attrs, :source),
      type: attrs |> fetch(:type) |> normalise_type(),
      required: fetch(attrs, :required) == true,
      default: fetch(attrs, :default)
    }
  end

  @doc """
  The JSON-safe form.

  A plain map is normalised first: a definition built by hand can hold one,
  and serialising it is not the moment to find that out.
  """
  @spec to_map(t() | map() | keyword()) :: map()
  def to_map(%__MODULE__{} = variable) do
    %{
      "name" => variable.name,
      "description" => variable.description,
      "source" => variable.source,
      "type" => to_string(variable.type),
      "required" => variable.required,
      "default" => variable.default
    }
  end

  def to_map(attrs) when is_map(attrs) or is_list(attrs), do: attrs |> normalise() |> to_map()

  defp fetch(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))

  # Types come from a closed set, so an unknown one falls back to :string rather
  # than minting an atom from whatever arrived.
  @types ~w(string integer float boolean map list)a
  defp normalise_type(nil), do: :string
  defp normalise_type(type) when type in @types, do: type

  defp normalise_type(type) when is_binary(type) do
    Enum.find(@types, :string, &(to_string(&1) == type))
  end

  defp normalise_type(_), do: :string
end

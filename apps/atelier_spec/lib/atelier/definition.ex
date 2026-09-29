defmodule Atelier.Definition do
  @moduledoc """
  What an agent *is*, as data.

  This is the single most important type in the library, because it is the thing
  that gets versioned, diffed, reviewed, published, transferred between
  environments, and written into consumers' test suites. Everything else is
  machinery around moving it.

  Two properties it must hold, and the reasons they are not negotiable:

  **Self-contained.** A definition stores resolved values, never references that
  can drift. A version that renders differently next month because something it
  pointed at changed underneath is not a version — it is a rumour about one. This
  is also what makes a definition portable: it can be read by an environment that
  shares none of our rows.

  **Deterministically hashable.** `content_hash/1` has to produce the same digest
  for the same definition on any machine, in any Elixir release, forever. Drift
  detection between environments, approval-binds-to-content, and no-churn export
  files all rest on it. Map iteration order does not, so the hash is taken over a
  canonical form with every key sorted — see `canonical_form/1`.

  ## Shape

  Fields carry no provider keys and no host identifiers. `model` names a provider
  and a model as **strings**, and `config :atelier, providers:` is what turns
  the first into something that can spend — see `Atelier.Providers`. That table
  is config, which no definition can reach, so a name it does not hold resolves
  to nothing rather than to somewhere else to send the money.
  """

  alias Atelier.Definition.ContextVariable

  @format_version 1

  @enforce_keys [:agent_key]
  defstruct agent_key: nil,
            name: nil,
            description: nil,
            system_prompt: "",
            context_variables: [],
            tools: [],
            output_schema: nil,
            middleware: [],
            model: %{},
            fallback_models: [],
            subagents: [],
            metadata: %{},
            format_version: @format_version

  @type t :: %__MODULE__{
          agent_key: String.t(),
          name: String.t() | nil,
          description: String.t() | nil,
          system_prompt: String.t(),
          context_variables: [ContextVariable.t()],
          tools: [String.t()],
          output_schema: map() | nil,
          middleware: [map()],
          model: map(),
          fallback_models: [map()],
          subagents: [map()],
          metadata: map(),
          format_version: pos_integer()
        }

  @doc "The format version this build of the library writes."
  @spec format_version() :: pos_integer()
  def format_version, do: @format_version

  @doc """
  Build a definition from a plain map or keyword list.

  Unknown keys are an error rather than being ignored: a typo in a definition is
  a field that silently does not exist, which surfaces months later as behaviour
  nobody can explain.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, term()}
  def new(attrs) when is_list(attrs), do: attrs |> Map.new() |> new()

  def new(attrs) when is_map(attrs) do
    attrs = atomise_keys(attrs)
    known = __struct__() |> Map.from_struct() |> Map.keys()

    case Enum.reject(Map.keys(attrs), &(&1 in known)) do
      [] -> build(attrs)
      unknown -> {:error, {:unknown_definition_fields, Enum.sort(unknown)}}
    end
  end

  @doc "Like `new/1`, raising on error."
  @spec new!(map() | keyword()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, definition} -> definition
      {:error, reason} -> raise ArgumentError, "invalid definition: #{inspect(reason)}"
    end
  end

  defp build(attrs) do
    case Map.get(attrs, :agent_key) do
      key when is_binary(key) and key != "" ->
        {:ok,
         struct(
           __MODULE__,
           attrs
           |> Map.put(:agent_key, key)
           |> Map.update(:context_variables, [], &ContextVariable.normalise_all/1)
           |> Map.put_new(:format_version, @format_version)
         )}

      other ->
        {:error, {:invalid_agent_key, other}}
    end
  end

  @doc """
  The definition as a JSON-safe map — the one wire format.

  The same shape is written to an export file, sent over the transfer API, and
  stored in `agent_versions.definition`. Three transports, one format: a second
  representation is a second thing to keep in sync, and it would not stay in sync.
  """
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{} = definition) do
    %{
      "format_version" => definition.format_version,
      "agent_key" => definition.agent_key,
      "name" => definition.name,
      "description" => definition.description,
      "system_prompt" => definition.system_prompt,
      "context_variables" => Enum.map(definition.context_variables, &ContextVariable.to_map/1),
      "tools" => definition.tools,
      "output_schema" => definition.output_schema,
      "middleware" => definition.middleware,
      "model" => stringify(definition.model),
      "fallback_models" => Enum.map(definition.fallback_models, &stringify/1),
      "subagents" => Enum.map(definition.subagents, &stringify/1),
      "metadata" => stringify(definition.metadata)
    }
  end

  @doc "Rebuild a definition from `to_map/1` output."
  @spec from_map(map()) :: {:ok, t()} | {:error, term()}
  def from_map(map) when is_map(map) do
    attrs =
      map
      |> Map.new(fn {k, v} -> {to_existing_atom(k), v} end)
      |> Map.take([
        :format_version,
        :agent_key,
        :name,
        :description,
        :system_prompt,
        :context_variables,
        :tools,
        :output_schema,
        :middleware,
        :model,
        :fallback_models,
        :subagents,
        :metadata
      ])

    new(attrs)
  end

  @doc """
  A stable digest of the definition's content.

  Taken over `canonical_form/1`, so it does not depend on map ordering, on the
  Erlang term hash, or on which machine computed it. Two definitions with the
  same hash are the same definition; that is the claim the rest of the system
  leans on.
  """
  @spec content_hash(t() | map()) :: String.t()
  def content_hash(%__MODULE__{} = definition), do: definition |> to_map() |> content_hash()

  def content_hash(map) when is_map(map) do
    :sha256
    |> :crypto.hash(map |> canonical_form() |> Jason.encode!())
    |> Base.encode16(case: :lower)
  end

  @doc """
  A canonical, order-independent representation.

  Maps become **sorted lists of `[key, value]` pairs**, recursively. That is not
  valid definition JSON and is not meant to be read back — it exists so that two
  equal definitions serialise identically regardless of how their maps happened
  to be built. Encoding a map directly would not give that: map iteration order
  is an implementation detail, and a hash that depends on one is a hash that
  changes for no reason.
  """
  @spec canonical_form(term()) :: term()
  def canonical_form(map) when is_map(map) and not is_struct(map) do
    map
    |> Enum.map(fn {k, v} -> [to_string(k), canonical_form(v)] end)
    |> Enum.sort_by(&hd/1)
  end

  def canonical_form(list) when is_list(list), do: Enum.map(list, &canonical_form/1)
  def canonical_form(atom) when is_atom(atom) and not is_nil(atom), do: to_string(atom)
  def canonical_form(other), do: other

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(other), do: other

  defp atomise_keys(map) do
    Map.new(map, fn
      {k, v} when is_binary(k) -> {to_existing_atom(k), v}
      {k, v} -> {k, v}
    end)
  end

  # Definition keys are a closed set defined by this struct, so an unrecognised
  # string key must not mint an atom — it is either a typo or hostile input, and
  # `new/1` reports it either way.
  defp to_existing_atom(value) when is_atom(value), do: value

  defp to_existing_atom(value) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> :__unknown__
  end

  @doc """
  Whether the host assembles this agent's prompt at runtime.

  Some agents are built from a prompt the application composes per request —
  from a feed, a template, a caller's argument — rather than from the version
  published here. The builder still holds a definition for them, and editing it
  changes nothing that runs.

  A host declares this by setting `"prompt_assembled_at_runtime" => true` in the
  definition's metadata. The screens then say so, because an agent whose edits go
  nowhere is worth knowing about *before* somebody spends a review cycle on it,
  and there is no way to infer it from here.
  """
  @spec prompt_assembled_at_runtime?(t()) :: boolean()
  def prompt_assembled_at_runtime?(%__MODULE__{metadata: metadata}) when is_map(metadata) do
    Map.get(metadata, "prompt_assembled_at_runtime") == true or
      Map.get(metadata, :prompt_assembled_at_runtime) == true
  end

  def prompt_assembled_at_runtime?(_definition), do: false
end

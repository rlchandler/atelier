defmodule Atelier.Transfer.Validate do
  @moduledoc """
  Whether a definition from elsewhere can actually run here.

  A definition valid in the environment that produced it may be unrunnable in the
  one receiving it — a tool implemented there and not here, a provider with a key
  there and none here. Catching that at transfer time turns it into a warning
  next to the thing that caused it, instead of a publish that fails later in
  front of somebody who did not write it.

  Reported as findings rather than a refusal. A definition naming a tool nobody
  has implemented yet is a perfectly reasonable thing to land as a draft; it is
  just not a publishable one, and the publish gate already knows that.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Tools

  @typedoc "What is wrong, in terms the receiving environment can act on."
  @type finding :: %{kind: atom(), detail: String.t()}

  @doc "Every reason this definition would not run here. Empty means it would."
  @spec findings(Definition.t()) :: [finding()]
  def findings(%Definition{} = definition) do
    Enum.reject(
      [
        unimplemented_tools(definition),
        unbuildable_model(definition),
        missing_subagents(definition)
      ],
      &is_nil/1
    )
  end

  defp unimplemented_tools(definition) do
    case Tools.unimplemented(definition.tools) do
      [] ->
        nil

      missing ->
        %{
          kind: :unimplemented_tools,
          detail:
            "no implementation here for #{Enum.join(missing, ", ")} — this can land as a draft but cannot be published"
        }
    end
  end

  defp unbuildable_model(%Definition{model: %{"provider" => provider}})
       when is_binary(provider) do
    if Config.llm!().available?(safe_atom(provider)) do
      nil
    else
      %{
        kind: :provider_unavailable,
        detail: "no API key configured here for provider #{provider}"
      }
    end
  rescue
    # A provider name this host has never heard of is unavailable, which is the
    # finding — not a reason to fail the whole validation.
    _ -> %{kind: :provider_unavailable, detail: "provider #{provider} is not configured here"}
  end

  defp unbuildable_model(_definition), do: nil

  defp missing_subagents(%Definition{subagents: []}), do: nil

  defp missing_subagents(%Definition{subagents: subagents}) do
    missing =
      for subagent <- subagents,
          key = subagent["key"] || subagent["agent_key"],
          is_binary(key),
          is_nil(Definitions.get_agent_by_key(key)),
          do: key

    if missing == [],
      do: nil,
      else: %{
        kind: :missing_subagents,
        detail: "delegates not present here: #{Enum.join(missing, ", ")}"
      }
  end

  defp safe_atom(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> :__unknown_provider__
  end
end

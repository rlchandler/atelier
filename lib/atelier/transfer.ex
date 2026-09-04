defmodule Atelier.Transfer do
  @moduledoc """
  Moving definitions between environments, in either direction.

  Four operations, and the asymmetry between them is the whole design:

    * **list** — what an environment has: agents, their live version, content
      hash, updated-at
    * **fetch** — one definition, live or by version number
    * **describe** — format version and label, so a transfer across incompatible
      formats fails clearly rather than moving something half-understood
    * **receive** — accept a definition and store it as a **draft**

  `receive` is the only one that writes, and the only thing it can write is a
  draft. It cannot publish, activate, retarget, or overwrite. That single
  restriction is what makes key-only authentication tolerable: the worst a leaked
  key does is read definitions and litter drafts.

  Landing a definition is deliberately not the same as adopting it. It arrives as
  a proposal, is validated against *this* environment, and reaches production
  only through a change request here.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition

  @doc "The wire envelope for one definition."
  @spec envelope(Definition.t(), keyword()) :: map()
  def envelope(%Definition{} = definition, opts \\ []) do
    %{
      "format_version" => definition.format_version,
      "agent_key" => definition.agent_key,
      "version" => Keyword.get(opts, :version),
      "content_hash" => Definition.content_hash(definition),
      "definition" => Definition.to_map(definition),
      "source" => %{
        "environment" => Keyword.get(opts, :environment),
        "exported_at" => Keyword.get(opts, :exported_at)
      }
    }
  end

  @doc "Read a definition back out of an envelope, checking the hash it claims."
  @spec open(map()) :: {:ok, Definition.t(), map()} | {:error, term()}
  def open(%{"definition" => payload} = envelope) do
    with {:ok, definition} <- Definition.from_map(payload),
         :ok <- verify_hash(definition, envelope) do
      {:ok, definition, provenance(envelope)}
    end
  end

  def open(_envelope), do: {:error, :malformed_envelope}

  # A hash that does not match its payload means the two disagree about what was
  # sent. Which one is right is unanswerable, so neither is used.
  defp verify_hash(definition, envelope) do
    case Map.get(envelope, "content_hash") do
      nil ->
        :ok

      claimed ->
        if Definition.content_hash(definition) == claimed, do: :ok, else: {:error, :hash_mismatch}
    end
  end

  defp provenance(envelope) do
    source = Map.get(envelope, "source") || %{}

    %{
      environment: source["environment"],
      version: Map.get(envelope, "version"),
      hash: Map.get(envelope, "content_hash")
    }
  end
end

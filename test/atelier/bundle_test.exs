defmodule Atelier.BundleTest do
  @moduledoc """
  The format everything moves in: a file, a migration, a transfer.

  What is checked here is what a file can be held to without a database — that
  it round-trips, that it carries only what it was given, and that a format
  this build does not understand is refused rather than half-read.
  """

  use ExUnit.Case, async: true

  alias Atelier.Bundle

  defp definition(key, attrs \\ %{}) do
    Atelier.new_definition!(
      Map.merge(
        %{
          agent_key: key,
          name: key,
          system_prompt: "You are #{key}.",
          model: %{"provider" => "anthropic", "model" => "claude-sonnet-5"}
        },
        attrs
      )
    )
  end

  describe "encode/2" do
    test "round-trips a definition, hash and all" do
      {:ok, decoded} = [definition("support:triage")] |> Bundle.encode() |> Bundle.decode()

      assert [%{"definition" => stored, "content_hash" => hash}] =
               Bundle.section(decoded, :agents)

      assert stored["agent_key"] == "support:triage"
      assert stored["system_prompt"] == "You are support:triage."
      assert hash == Atelier.content_hash(definition("support:triage"))
    end

    test "carries only the sections it was given" do
      # Partial is the point: one agent travels on its own, and a reader can
      # tell "no chains" from "chains, none of them".
      {:ok, decoded} = [agents: [definition("a")]] |> Bundle.encode() |> Bundle.decode()

      assert Bundle.present_sections(decoded) == ["agents"]
      assert Bundle.section(decoded, :chains) == []
      refute Map.has_key?(decoded, "chains")
    end

    test "is byte-stable, so a file that changed means something changed" do
      parts = [agents: [definition("a"), definition("b")]]
      frozen = [frozen_at: "2026-01-01T00:00:00Z"]

      assert Bundle.encode(parts, frozen) == Bundle.encode(parts, frozen)
    end

    test "an empty bundle is still a bundle" do
      {:ok, decoded} = [] |> Bundle.encode() |> Bundle.decode()

      assert Bundle.present_sections(decoded) == []
      assert decoded["format_version"] == Bundle.format_version()
    end

    test "a chain travels as its steps" do
      chain = %{key: "infra", name: "Infra", description: nil, steps: [%{"name" => "One"}]}

      {:ok, decoded} = [chains: [chain]] |> Bundle.encode() |> Bundle.decode()

      assert [%{"key" => "infra", "steps" => [%{"name" => "One"}]}] =
               Bundle.section(decoded, :chains)
    end
  end

  describe "decode/1" do
    test "refuses a format this build does not know" do
      # Rather than importing something half-understood: a later version may
      # carry sections or fields this one would silently drop.
      later = %{"kind" => "atelier_bundle", "format_version" => Bundle.format_version() + 1}

      assert {:error, {:unsupported_format, _found, _known}} = Bundle.decode(later)
    end

    test "refuses something that is not a bundle at all" do
      assert {:error, :not_a_bundle} = Bundle.decode(%{"kind" => "agent_definition"})
      assert {:error, {:unreadable, _}} = Bundle.decode("not json")
    end
  end
end

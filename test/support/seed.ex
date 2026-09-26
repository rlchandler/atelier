defmodule Atelier.Seed do
  @moduledoc """
  The agents, tools, middleware contracts, cases and chain the suite runs
  against: a frozen bundle plus one chain, imported the way a host's
  migrations import theirs.

  The bundle is the one the first host shipped, kept here as test data. Its
  keys — `conversation`, `onboarding:idle`, `infra_build:terraform-generator`,
  the `infra_build` chain — are what the moved tests were written against,
  and the support tools and middleware in this directory fulfil its
  contracts.
  """

  alias Atelier.Migration
  alias Atelier.Migration.ChainBuilder

  @bundle Path.expand("seed/bundle.json", __DIR__)

  @doc "The agent the conversation tests use."
  def conversation_key, do: "conversation"

  @doc "The chain key."
  def chain_key, do: "infra_build"

  @doc "Every agent key the bundle carries."
  def agent_keys do
    @bundle
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("agents")
    |> Enum.map(& &1["definition"]["agent_key"])
    |> Enum.sort()
  end

  @doc "The infra-build chain's steps, in order, as `%{name:, position:}`."
  def chain_steps do
    case Atelier.chain_version(chain_key()) do
      nil -> []
      version -> Enum.map(version.steps, &%{name: &1["name"], position: &1["position"]})
    end
  end

  @doc "The key one chain step's agent is adopted under."
  def infra_build_key(%{name: name}), do: infra_build_key(name)
  def infra_build_key("infra_build:" <> _ = key), do: key

  def infra_build_key(name) when is_binary(name),
    do: "infra_build:" <> (name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-"))

  @doc "The onboarding agent for a step."
  def onboarding_key(step), do: "onboarding:" <> step

  @doc """
  Import everything. Idempotent: what is already present is skipped, which is
  also what lets the chain's case land on a second pass.
  """
  @spec seed() :: :ok
  def seed do
    Migration.import_bundle(@bundle)
    Migration.import_chains([chain()])
    Migration.import_bundle(@bundle)
    Atelier.invalidate_all()
    :ok
  end

  defp chain do
    ChainBuilder.new()
    |> ChainBuilder.key(chain_key())
    |> ChainBuilder.name("Infrastructure build")
    |> ChainBuilder.description("Requirements in, planned infrastructure out.")
    |> ChainBuilder.add_step(
      name: "Generate Infrastructure List",
      agent_key: "infra_build:generate-infrastructure-list",
      handoff: :accumulate
    )
    |> ChainBuilder.add_step(
      name: "Terraform Generator",
      agent_key: "infra_build:terraform-generator",
      handoff: :accumulate,
      verify: "terraform",
      repair: %{max: 3},
      context: ["workdir"]
    )
    |> ChainBuilder.add_step(
      name: "Cost Estimator",
      agent_key: "infra_build:cost-estimator",
      handoff: :accumulate,
      context: ["workdir"]
    )
    |> ChainBuilder.add_step(
      name: "Run Plan",
      agent_key: "infra_build:run-plan",
      handoff: :accumulate,
      gate: :approval,
      verify: "plan",
      repair: %{max: 3, step: "Terraform Generator"},
      context: ["workdir"]
    )
    |> ChainBuilder.add_step(
      name: "Ensure Data Safety",
      agent_key: "infra_build:ensure-data-safety",
      handoff: :accumulate,
      context: ["plan_json"]
    )
    |> ChainBuilder.build()
  end
end

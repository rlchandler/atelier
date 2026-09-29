defmodule Atelier.Test.Seed do
  @moduledoc """
  The agents, tools, middleware contracts, cases and composition the suite runs
  against: a frozen bundle plus one composition, imported the way a host's
  migrations import theirs.

  The bundle is the one the first host shipped, kept here as test data. Its
  keys — `conversation`, `onboarding:idle`, `infra_build:terraform-generator` —
  are what the moved tests were written against, and the support tools and
  middleware in this directory fulfil its contracts.
  """

  alias Atelier.Migration

  # `priv`, not a path relative to this file: the kit ships, and a shipped
  # module is read out of the built application rather than out of a checkout.
  @spec bundle_path() :: String.t()
  def bundle_path, do: Application.app_dir(:atelier, "priv/seed/bundle.json")

  @doc "The agent the conversation tests use."
  def conversation_key, do: "conversation"

  @doc "Every agent key the bundle carries."
  def agent_keys do
    bundle_path()
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!("agents")
    |> Enum.map(& &1["definition"]["agent_key"])
    |> Enum.sort()
  end

  @doc "The seeded composition's nodes, in order, as `%{name:, position:}`."
  def composition_nodes_in_order do
    case Atelier.composition_version(composition_key()) do
      nil ->
        []

      version ->
        version.topology
        |> Atelier.Compositions.Topology.nodes()
        |> Enum.with_index()
        |> Enum.map(fn {node, index} -> %{name: node["label"], position: index} end)
    end
  end

  @doc "The key one composition node's agent is adopted under."
  def infra_build_key(%{name: name}), do: infra_build_key(name)
  def infra_build_key("infra_build:" <> _ = key), do: key

  def infra_build_key(name) when is_binary(name),
    do: "infra_build:" <> (name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-"))

  @doc "The onboarding agent for a step."
  def onboarding_key(step), do: "onboarding:" <> step

  @doc """
  Import everything. Idempotent: what is already present is skipped, so calling
  it twice writes nothing the second time.

  The bundle is read twice on purpose, either side of the composition. The
  agents have to exist first, because creating a version pins each node to the
  agent version live at the time; the composition has to exist before its case,
  because a case whose subject is missing is skipped. Reading the bundle again
  lands that case, and skips everything already there.
  """
  @spec seed() :: :ok
  def seed do
    Migration.import_bundle(bundle_path())
    seed_composition()
    Migration.import_bundle(bundle_path())
    Atelier.invalidate_all()
    :ok
  end

  @doc "The seeded composition's key."
  @spec composition_key() :: String.t()
  def composition_key, do: "infra_build"

  # Five agents in a line, authored the way a chain is authored and normalised
  # by the chain pattern into the topology the engine runs. Created here rather
  # than carried in the bundle so the authoring path is exercised on every run.
  defp seed_composition do
    unless Atelier.Compositions.get(composition_key()) do
      {:ok, _composition, _version} =
        Atelier.Compositions.create(composition_key(), "chain", authored_nodes(),
          name: "Infrastructure build",
          status: "published",
          supplied: ["messages", "workdir", "plan_json"]
        )

      composition = Atelier.Compositions.get(composition_key())
      [version | _] = Atelier.Compositions.versions(composition)
      {:ok, _} = Atelier.Compositions.activate(composition, version)
    end

    :ok
  end

  defp authored_nodes do
    [
      %{
        "label" => "Generate Infrastructure List",
        "agent_key" => "infra_build:generate-infrastructure-list"
      },
      %{
        "label" => "Terraform Generator",
        "agent_key" => "infra_build:terraform-generator",
        "verify" => "terraform",
        "repair" => %{"max" => 3}
      },
      %{"label" => "Cost Estimator", "agent_key" => "infra_build:cost-estimator"},
      %{
        "label" => "Run Plan",
        "agent_key" => "infra_build:run-plan",
        "gate" => "approval",
        "verify" => "plan"
      },
      %{"label" => "Ensure Data Safety", "agent_key" => "infra_build:ensure-data-safety"}
    ]
  end
end

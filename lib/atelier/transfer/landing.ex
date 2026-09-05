defmodule Atelier.Transfer.Landing do
  @moduledoc """
  Where a transferred definition arrives: as a draft, and nowhere near live.

  Three rules, and each one exists because the alternative is a way to get to
  production without review.

  **It lands as a draft.** Never published, never activated, never the live
  version. Going live requires someone logging into this environment and taking
  it through a change request here.

  **It never clobbers.** If an agent already has an open draft or change request,
  the arrival becomes a *new proposed version alongside* it rather than replacing
  it. Somebody's in-progress work is not the transfer's to overwrite.

  **It records where it came from.** Source environment, source version, source
  hash, direction, when, and who. "Who moved this here" is the first question
  anyone asks about a definition they did not write.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Transfer, as: TransferRecord
  alias Atelier.Transfer.Validate

  @doc """
  Land a definition here.

  Returns the version it created plus any findings — reasons it would not run
  here. Findings do not prevent landing: a definition naming a tool nobody has
  implemented is a reasonable draft and an unpublishable one, and the publish
  gate already knows the difference.
  """
  @spec land(Definition.t(), map(), keyword()) ::
          {:ok, %{version: term(), findings: [map()], clobbered?: boolean()}} | {:error, term()}
  def land(%Definition{} = definition, provenance, opts \\ []) do
    case Definitions.get_agent_by_key(definition.agent_key) do
      nil ->
        # An agent this environment has never seen arrives as an authored one
        # with the transfer as its first draft — the strongest thing a transfer
        # can do is still create a draft.
        with {:ok, agent} <- create_for_transfer(definition) do
          do_land(agent, definition, provenance, opts)
        end

      agent ->
        do_land(agent, definition, provenance, opts)
    end
  end

  defp create_for_transfer(definition) do
    if Definitions.valid_key?(definition.agent_key) do
      %Atelier.Schema.Agent{}
      |> Atelier.Schema.Agent.changeset(%{
        key: definition.agent_key,
        name: definition.name || definition.agent_key,
        description: definition.description,
        construction_path: "authored"
      })
      |> repo().insert()
    else
      {:error, {:unknown_agent, definition.agent_key}}
    end
  end

  defp do_land(%Agent{} = agent, definition, provenance, opts) do
    had_draft? = not is_nil(agent.draft_version_id)

    attrs = [
      # `proposed` rather than `draft` when something is already open: it is a
      # real candidate somebody sent, and it should not look like the local
      # editor's scratch copy.
      status: if(had_draft?, do: "proposed", else: "draft"),
      origin: "transferred",
      source_environment: provenance[:environment],
      source_version: provenance[:version],
      source_hash: provenance[:hash],
      transferred_at: DateTime.utc_now(),
      changelog: Keyword.get(opts, :changelog, changelog_for(provenance))
    ]

    with {:ok, version} <- Definitions.create_version(agent, definition, attrs) do
      unless had_draft? do
        agent
        |> Agent.changeset(%{
          draft_version_id: version.id,
          draft_held_by: nil,
          draft_held_at: nil
        })
        |> repo().update!()
      end

      record(agent, version, provenance, opts)

      {:ok,
       %{
         version: version,
         findings: Validate.findings(definition),
         clobbered?: false,
         alongside_existing?: had_draft?
       }}
    end
  end

  defp changelog_for(%{environment: environment, version: version})
       when is_binary(environment) and is_integer(version) do
    "Transferred from #{environment} v#{version}"
  end

  defp changelog_for(%{environment: environment}) when is_binary(environment) do
    "Transferred from #{environment}"
  end

  defp changelog_for(_provenance), do: "Transferred"

  defp record(agent, version, provenance, opts) do
    %TransferRecord{}
    |> TransferRecord.changeset(%{
      environment_id: Keyword.get(opts, :environment_id),
      environment_name: provenance[:environment],
      direction: Keyword.get(opts, :direction, "received"),
      agent_key: agent.key,
      source_version: provenance[:version],
      content_hash: version.content_hash,
      landed_version_id: version.id,
      actor_id: Keyword.get(opts, :actor_id),
      outcome: "landed"
    })
    |> repo().insert!()
  end

  defp repo, do: Config.repo!()
end

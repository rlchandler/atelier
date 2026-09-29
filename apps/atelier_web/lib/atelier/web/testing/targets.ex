defmodule Atelier.Web.Testing.Targets do
  @moduledoc """
  What a run can be run against, named the way a reader would name it.

  A target is a definition plus the words for it: "draft", "unsaved draft",
  "v7", "v7 (live)". The words matter more than the hash — a run labelled by
  its target answers "what did this run" at a glance, and the hash is there for
  when two runs with the same words disagree.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Drafts
  alias Atelier.Schema.Agent

  @enforce_keys [:label, :definition, :target]
  defstruct [:label, :definition, :version_id, :target]

  @type t :: %__MODULE__{
          label: String.t(),
          definition: Definition.t() | Atelier.Schema.ToolContract.t() | map(),
          version_id: String.t() | nil,
          target: {atom(), String.t() | integer()}
        }

  @doc """
  Every target an agent offers: its open draft first, then its versions,
  newest first, with the live one said to be live.
  """
  @spec for_agent(Agent.t()) :: [t()]
  def for_agent(%Agent{} = agent) do
    draft =
      case Drafts.get(agent) do
        nil -> []
        draft -> [from_version(draft, "draft", {:draft, draft.id})]
      end

    versions =
      agent
      |> Definitions.versions()
      |> Enum.reject(&(&1.status == "draft"))
      |> Enum.map(fn version ->
        live? = version.id == agent.active_version_id
        label = "v#{version.version}" <> if(live?, do: " (live)", else: "")
        from_version(version, label, {:version, version.version})
      end)

    Enum.reject(draft ++ versions, &is_nil/1)
  end

  @doc "The target a run defaults to: the draft when one is open, else the live version."
  @spec default(Agent.t()) :: t() | nil
  def default(%Agent{} = agent), do: agent |> for_agent() |> List.first()

  @doc """
  The draft editor's working copy, which may not be saved yet.

  Labelled "unsaved draft" when it differs from the saved draft, because a run
  against edits nobody has saved is a thing to be told about.
  """
  @spec working(Definition.t(), map() | nil) :: t()
  def working(%Definition{} = working, draft) do
    hash = Definition.content_hash(working)

    case draft do
      %{content_hash: ^hash, id: id} ->
        %__MODULE__{label: "draft", definition: working, version_id: id, target: {:draft, id}}

      %{id: id} ->
        %__MODULE__{
          label: "unsaved draft",
          definition: working,
          version_id: id,
          target: {:working, hash}
        }

      nil ->
        %__MODULE__{label: "unsaved draft", definition: working, target: {:working, hash}}
    end
  end

  @doc "A tool contract: the only thing a tool run can be against."
  @spec for_tool(Atelier.Schema.ToolContract.t()) :: t()
  def for_tool(%Atelier.Schema.ToolContract{} = contract) do
    %__MODULE__{
      label: "contract v#{contract.version}",
      definition: contract,
      target: {:contract, contract.version}
    }
  end

  @doc """
  A composition's targets: its open draft first, then its versions, newest first,
  the live one said to be live.
  """
  @spec for_composition(Atelier.Schema.Composition.t()) :: [t()]
  def for_composition(%Atelier.Schema.Composition{} = composition) do
    draft =
      case Atelier.Compositions.draft(composition) do
        nil -> []
        draft -> [composition_target(draft, "draft")]
      end

    versions =
      composition
      |> Atelier.Compositions.versions()
      |> Enum.reject(&(&1.status == "draft"))
      |> Enum.map(fn version ->
        live? = version.id == composition.active_version_id

        composition_target(
          version,
          "composition v#{version.version}" <> if(live?, do: " (live)", else: "")
        )
      end)

    draft ++ versions
  end

  defp composition_target(version, label) do
    %__MODULE__{
      label: label,
      definition: version,
      version_id: version.id,
      target: {:composition_version, version.version}
    }
  end

  @doc "One frozen version."
  @spec for_version(map()) :: t() | nil
  def for_version(%{version: number} = version),
    do: from_version(version, "v#{number}", {:version, number})

  defp from_version(version, label, target) do
    case Definition.from_map(version.definition) do
      {:ok, definition} ->
        %__MODULE__{label: label, definition: definition, version_id: version.id, target: target}

      _ ->
        nil
    end
  end

  @doc "The target at `index`, or the first."
  @spec at([t()], term()) :: t() | nil
  def at([], _index), do: nil

  def at(targets, index) when is_binary(index) do
    case Integer.parse(index) do
      {n, _} -> at(targets, n)
      :error -> List.first(targets)
    end
  end

  def at(targets, index) when is_integer(index),
    do: Enum.at(targets, index) || List.first(targets)

  def at(targets, _index), do: List.first(targets)
end

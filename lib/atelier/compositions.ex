defmodule Atelier.Compositions do
  @moduledoc """
  Compositions and their versions: reading, authoring, publishing.

  What a chain context was, for every pattern rather than one. A composition
  holds a key, a name and a pattern; each version holds a topology, frozen and
  hashed like an agent's definition.

  A version is validated against both sets of rules when it is created — what
  is true of every topology, and what is true of this pattern's shape — so an
  illegal arrangement is refused here rather than discovered by a run.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Actor
  alias Atelier.Definition
  alias Atelier.Config
  alias Atelier.Patterns
  alias Atelier.Schema.Composition
  alias Atelier.Schema.CompositionVersion

  @doc "Every composition, by key."
  @spec list() :: [Composition.t()]
  def list,
    do: Composition |> where([c], is_nil(c.archived_at)) |> order_by(asc: :key) |> repo().all()

  @doc "One composition by key, or nil."
  @spec get(String.t()) :: Composition.t() | nil
  def get(key) when is_binary(key), do: repo().get_by(Composition, key: key)

  @doc "One version by id, or nil."
  @spec version(String.t()) :: CompositionVersion.t() | nil
  def version(id) when is_binary(id), do: repo().get(CompositionVersion, id)

  @doc "Every version of a composition, newest first."
  @spec versions(Composition.t()) :: [CompositionVersion.t()]
  def versions(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> order_by(desc: :version)
    |> repo().all()
  end

  @doc "The live version of `key`, or nil."
  @spec active_version(String.t()) :: CompositionVersion.t() | nil
  def active_version(key) when is_binary(key) do
    case get(key) do
      %Composition{active_version_id: id} when is_binary(id) -> repo().get(CompositionVersion, id)
      _ -> nil
    end
  end

  @doc """
  The compositions an agent is in: each with the nodes that run it, in its
  live version (`live`) and in its open draft (`draft`), as `%{label,
  agent_version}` (the version a node pins, nil when it follows live). A
  composition the agent is only in the draft of is listed too, with `live:
  []`, so a change on its way shows before it's published. By key.
  """
  @spec using(String.t()) :: [
          %{composition: Composition.t(), live: [map()], draft: [map()]}
        ]
  def using(agent_key) when is_binary(agent_key) do
    for {composition, live, draft} <- with_versions(),
        uses = %{
          composition: composition,
          live: nodes_running(live, agent_key),
          draft: nodes_running(draft, agent_key)
        },
        uses.live != [] or uses.draft != [],
        do: uses
  end

  @doc """
  Every agent in a composition, by key, with the keys of the compositions it's
  in (live version or open draft), for a list of agents to say so without a
  lookup per agent.
  """
  @spec keys_by_agent() :: %{String.t() => [String.t()]}
  def keys_by_agent do
    for {composition, live, draft} <- with_versions(),
        version <- [live, draft],
        version != nil,
        node <- Atelier.Compositions.Topology.nodes(version.topology),
        is_binary(node["agent_key"]),
        uniq: true do
      {node["agent_key"], composition.key}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # Every composition with its live version and open draft, two queries.
  defp with_versions do
    compositions = list()

    ids =
      compositions
      |> Enum.flat_map(&[&1.active_version_id, &1.draft_version_id])
      |> Enum.reject(&is_nil/1)

    versions =
      CompositionVersion |> where([v], v.id in ^ids) |> repo().all() |> Map.new(&{&1.id, &1})

    for composition <- compositions,
        do:
          {composition, versions[composition.active_version_id],
           versions[composition.draft_version_id]}
  end

  defp nodes_running(nil, _agent_key), do: []

  defp nodes_running(%CompositionVersion{topology: topology}, agent_key) do
    for node <- Atelier.Compositions.Topology.nodes(topology),
        node["agent_key"] == agent_key,
        do: %{label: node["label"] || node["id"], agent_version: node["agent_version"]}
  end

  @doc """
  Create a composition and its first version from an authored form.

  The pattern normalises what was authored into a topology, so a chain is still
  written as a list of steps.
  """
  @spec create(String.t(), String.t(), term(), keyword()) ::
          {:ok, Composition.t(), CompositionVersion.t()} | {:error, term()}
  def create(key, pattern_name, authored, opts \\ []) do
    with {:ok, module} <- pattern(pattern_name),
         {:ok, topology} <- module.normalise(authored) do
      repo().transaction(fn ->
        with {:ok, composition} <- insert_composition(key, pattern_name, opts),
             {:ok, version} <- create_version(composition, topology, opts) do
          {composition, version}
        else
          {:error, reason} -> repo().rollback(reason)
        end
      end)
      |> case do
        {:ok, {composition, version}} -> {:ok, composition, version}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Add a version to a composition, validated against its pattern.

  Each node is pinned to the agent version live at the moment the version is
  created, unless it says `follow_live`. That is what makes a published
  composition a frozen thing: publishing an agent afterwards changes what that
  agent does on its own and changes nothing this composition runs until it is
  republished. A node that asks to follow live is the deliberate exception.
  """
  @spec create_version(Composition.t(), map(), keyword()) ::
          {:ok, CompositionVersion.t()} | {:error, term()}
  def create_version(%Composition{} = composition, topology, opts \\ []) do
    supplied = Keyword.get_lazy(opts, :supplied, fn -> inherited_supplied(composition) end)
    topology = pin_nodes(topology)

    case Patterns.problems(composition.pattern, topology, supplied) do
      [] ->
        attrs = %{
          composition_id: composition.id,
          version: next_version(composition),
          status: Keyword.get(opts, :status, "draft"),
          pattern: composition.pattern,
          topology: topology,
          supplied: supplied,
          content_hash: Definition.content_hash(topology),
          changelog: Keyword.get(opts, :changelog)
        }

        %CompositionVersion{}
        |> CompositionVersion.changeset(attrs)
        |> repo().insert()

      problems ->
        {:error, {:illegal_topology, problems}}
    end
  end

  @doc """
  Make `version` the live one.

  A draft is refused. Live means frozen, and a live version somebody is still
  editing would make "what is production running" a question with no answer —
  and discarding that draft would delete what production runs.
  """
  @spec activate(Composition.t(), CompositionVersion.t()) ::
          {:ok, Composition.t()} | {:error, term()}
  def activate(%Composition{}, %CompositionVersion{status: "draft"}), do: {:error, :is_a_draft}

  def activate(%Composition{} = composition, %CompositionVersion{} = version) do
    save(composition, %{active_version_id: version.id})
  end

  @doc """
  What changed between two topologies, in the pattern's own vocabulary.

  A chain reports its steps in order; another pattern reports whatever its own
  shape makes meaningful. A pattern that does not implement `diff/2` gets the
  generic answer.
  """
  @spec diff(String.t(), map(), map()) :: [String.t()]
  def diff(pattern_name, before, now) do
    module = Patterns.get(pattern_name)

    if module && function_exported?(module, :diff, 2) do
      module.diff(before, now)
    else
      generic_diff(before, now)
    end
  end

  defp generic_diff(before, now) do
    was = MapSet.new(Atelier.Compositions.Topology.nodes(before), & &1["id"])
    is = MapSet.new(Atelier.Compositions.Topology.nodes(now), & &1["id"])

    added = MapSet.difference(is, was) |> MapSet.size()
    removed = MapSet.difference(was, is) |> MapSet.size()

    cond do
      added == 0 and removed == 0 -> []
      true -> ["#{added} node(s) added, #{removed} removed"]
    end
  end

  @doc """
  Author a composition in the builder: a row with no live version, and a
  version 1 draft.

  The first publish is what gives it a live version; until then production does
  not run it. `authored` is the pattern's own form — for a chain, the list of
  steps.
  """
  @spec author(map(), Actor.t()) ::
          {:ok, Composition.t(), CompositionVersion.t()} | {:error, term()}
  def author(attrs, %Actor{} = actor) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    key = attrs["key"] |> to_string() |> String.trim()
    authored = attrs["authored"] || []

    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      not Atelier.Definitions.valid_key?(key) ->
        {:error, {:invalid_key, key}}

      get(key) ->
        {:error, {:exists, key}}

      authored == [] ->
        {:error, :nothing_authored}

      true ->
        do_author(key, attrs, authored, actor)
    end
  end

  defp do_author(key, attrs, authored, actor) do
    Atelier.Actors.remember(actor)

    result =
      create(key, attrs["pattern"] || "chain", authored,
        name: blank_to_nil(attrs["name"]) || key,
        description: blank_to_nil(attrs["description"]),
        supplied: attrs["supplied"] || ["messages"],
        status: "draft",
        changelog: "Authored in the builder"
      )

    with {:ok, composition, draft} <- result,
         {:ok, composition} <- save(composition, %{draft_version_id: draft.id}) do
      {:ok, composition, draft}
    end
  end

  @doc """
  Open a draft from the live version, or return the one already open.

  A node that follows live keeps following live; a pinned one keeps its pin.
  Nothing is re-pinned by the act of opening a draft — the point of a draft is
  to change one thing, and a silent re-pin of everything else is not that.
  """
  @spec open_draft(Composition.t(), Actor.t()) ::
          {:ok, CompositionVersion.t()} | {:error, term()}
  def open_draft(%Composition{} = composition, %Actor{} = actor) do
    cond do
      not Actor.can?(actor, :draft) -> {:error, :forbidden}
      existing = draft(composition) -> {:ok, existing}
      is_nil(composition.active_version_id) -> {:error, :no_active_version}
      true -> do_open_draft(composition, actor)
    end
  end

  defp do_open_draft(composition, actor) do
    Atelier.Actors.remember(actor)
    live = repo().get(CompositionVersion, composition.active_version_id)

    with {:ok, draft} <-
           create_version(composition, live.topology,
             status: "draft",
             supplied: live.supplied,
             changelog: "Draft from v#{live.version}"
           ),
         {:ok, _} <- save(composition, %{draft_version_id: draft.id}) do
      {:ok, draft}
    end
  end

  @doc """
  Replace a draft's arrangement, from the pattern's authored form.

  Only a draft: a published version is frozen, and editing one in place is how
  "what did we ship" stops having an answer. The pattern normalises what it is
  handed, so the ids, the reads and the writes are recomputed from the order a
  person just changed.
  """
  @spec save_draft(CompositionVersion.t(), term(), Actor.t()) ::
          {:ok, CompositionVersion.t()} | {:error, term()}
  def save_draft(%CompositionVersion{status: "draft"} = draft, authored, %Actor{} = actor) do
    with true <- Actor.can?(actor, :draft) or {:error, :forbidden},
         {:ok, module} <- pattern(draft.pattern),
         {:ok, topology} <- module.normalise(authored),
         [] <- Patterns.problems(draft.pattern, topology, draft.supplied) do
      draft
      |> CompositionVersion.changeset(%{
        topology: pin_nodes(topology),
        content_hash: Definition.content_hash(topology)
      })
      |> repo().update()
    else
      {:error, reason} -> {:error, reason}
      problems when is_list(problems) -> {:error, {:illegal_topology, problems}}
    end
  end

  def save_draft(%CompositionVersion{status: status}, _authored, %Actor{}),
    do: {:error, {:not_a_draft, status}}

  @doc """
  Discard the open draft. The live version is untouched.

  Refused while a change request proposes this draft, for the same reason an
  agent's is: the request's candidate is this version row, and deleting it
  leaves a request that can never publish and cannot say why.
  """
  @spec discard_draft(Composition.t(), Actor.t()) :: {:ok, Composition.t()} | {:error, term()}
  def discard_draft(%Composition{} = composition, %Actor{} = actor) do
    cond do
      not Actor.can?(actor, :draft) ->
        {:error, :forbidden}

      is_nil(composition.draft_version_id) ->
        {:ok, composition}

      request = Atelier.ChangeRequests.open_for_version(composition.draft_version_id) ->
        {:error, {:proposed, request.id}}

      true ->
        id = composition.draft_version_id

        # One transaction: a deleted version with the pointer still naming it is
        # a composition no screen can load.
        repo().transaction(fn ->
          repo().delete_all(from(v in CompositionVersion, where: v.id == ^id))

          case save(composition, %{draft_version_id: nil}) do
            {:ok, composition} -> composition
            {:error, reason} -> repo().rollback(reason)
          end
        end)
    end
  end

  @doc """
  A version's arrangement in its pattern's authored form, for an editor.

  Empty for a pattern that has no editor, which is how a screen knows to show
  the topology rather than a form.
  """
  @spec authored(CompositionVersion.t()) :: term()
  def authored(%CompositionVersion{} = version) do
    module = Patterns.get(version.pattern)

    if module && function_exported?(module, :authored, 1),
      do: module.authored(version.topology),
      else: []
  end

  @doc "Apply one editor operation to an authored form, through its pattern."
  @spec edit(String.t(), term(), atom(), map()) :: term()
  def edit(pattern_name, authored, operation, params) do
    module = Patterns.get(pattern_name)

    if module && function_exported?(module, :edit, 3),
      do: module.edit(authored, operation, params),
      else: authored
  end

  @doc "The settings a node's form offers under `pattern_name`."
  @spec settings(String.t()) :: [map()]
  def settings(pattern_name) do
    module = Patterns.get(pattern_name)

    if module && function_exported?(module, :settings, 0), do: module.settings(), else: []
  end

  defp save(%Composition{} = composition, attrs) do
    composition |> Composition.changeset(attrs) |> repo().update()
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  @doc "A composition's open draft version, or nil."
  @spec draft(Composition.t()) :: CompositionVersion.t() | nil
  def draft(%Composition{draft_version_id: nil}), do: nil
  def draft(%Composition{draft_version_id: id}), do: repo().get(CompositionVersion, id)

  @doc """
  The definition a node runs: the version it pins, or live when it pins none.
  """
  @spec resolve_node(CompositionVersion.t(), map()) ::
          {:ok, Atelier.Definition.t()} | {:error, term()}
  def resolve_node(%CompositionVersion{}, node) do
    opts = if version = node["agent_version"], do: [version: version], else: []

    {:ok, Atelier.Resolver.resolve(node["agent_key"], opts)}
  rescue
    error -> {:error, Exception.message(error)}
  end

  @doc "The definition the node with `agent_key` runs in `key`'s live version."
  @spec node_definition(String.t(), String.t()) :: Atelier.Definition.t() | nil
  def node_definition(key, agent_key) do
    with version when not is_nil(version) <- active_version(key),
         node when not is_nil(node) <-
           Enum.find(
             Atelier.Compositions.Topology.nodes(version.topology),
             &(&1["agent_key"] == agent_key)
           ),
         {:ok, definition} <- resolve_node(version, node) do
      definition
    else
      _ -> nil
    end
  end

  @doc "The definition the first node of a composition runs, or nil."
  @spec first_node_definition(Composition.t()) :: Atelier.Definition.t() | nil
  def first_node_definition(%Composition{} = composition) do
    with version when not is_nil(version) <- active_version(composition.key),
         [node | _] <- Atelier.Compositions.Topology.entry_nodes(version.topology),
         {:ok, definition} <- resolve_node(version, node) do
      definition
    else
      _ -> nil
    end
  end

  defp insert_composition(key, pattern, opts) do
    %Composition{}
    |> Composition.changeset(%{
      key: key,
      pattern: pattern,
      name: Keyword.get(opts, :name),
      description: Keyword.get(opts, :description)
    })
    |> repo().insert()
  end

  defp pattern(name) do
    case Patterns.get(name) do
      nil -> {:error, {:unknown_pattern, name, Patterns.names()}}
      module -> {:ok, module}
    end
  end

  # A node pinned already keeps its pin — a re-pin drops it first, and a node
  # that follows live is left alone so it keeps following.
  defp pin_nodes(topology) when is_map(topology) do
    case Atelier.Compositions.Topology.nodes(topology) do
      [] -> topology
      nodes -> Map.put(topology, "nodes", Enum.map(nodes, &pin_node/1))
    end
  end

  defp pin_nodes(topology), do: topology

  # "Follow live" means follow live, so the pin goes. A node carrying both was
  # possible and the pin quietly won, which reads as a node that says it tracks
  # the agent and does not.
  defp pin_node(%{"follow_live" => true} = node), do: Map.delete(node, "agent_version")
  defp pin_node(%{"agent_version" => version} = node) when is_integer(version), do: node

  defp pin_node(node) do
    case Atelier.Definitions.active_definition(node["agent_key"]) do
      {:ok, _definition, version} -> Map.put(node, "agent_version", version.version)
      _ -> node
    end
  end

  # A new version of an existing composition is held to the contract the last
  # one recorded, unless the caller names a different one. The alternative —
  # defaulting to nothing supplied — refuses every re-pin and every draft off a
  # published version whose first node reads something the run hands in.
  defp inherited_supplied(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> order_by([v], desc: v.version)
    |> limit(1)
    |> select([v], v.supplied)
    |> repo().one() || []
  end

  defp next_version(%Composition{id: id}) do
    CompositionVersion
    |> where([v], v.composition_id == ^id)
    |> select([v], max(v.version))
    |> repo().one()
    |> case do
      nil -> 1
      max -> max + 1
    end
  end

  defp repo, do: Config.repo!()
end

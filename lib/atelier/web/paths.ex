defmodule Atelier.Web.Paths do
  @moduledoc """
  Link building, from the prefix the router handed us.

  A library cannot use verified routes: `~p` resolves against the host's
  endpoint, and reaching for that would tie the package to one application. The
  mount point arrives in the session instead, and every link is built from it —
  so the same code works mounted at `/agents`, at `/dev/agent-builder`, or
  anywhere else the host chose.

  Internal. The public API is `Atelier`.
  """

  @doc """
  The mount prefix, recovered from a request path.

  `drop` is how many segments this route added on top of the mount point — 0 for
  the index, 1 for `/:agent_key`, 3 for `/:agent_key/versions/:version`. The
  router cannot supply the prefix directly, because its `path` argument is
  relative to whatever scope the host wrapped it in.
  """
  @spec prefix(String.t(), non_neg_integer()) :: String.t()
  def prefix(request_path, drop) when is_binary(request_path) and is_integer(drop) do
    segments = request_path |> String.split("/", trim: true)
    kept = Enum.take(segments, max(length(segments) - drop, 0))

    case kept do
      [] -> ""
      kept -> "/" <> Enum.join(kept, "/")
    end
  end

  @doc """
  The mount prefix, recovered from the live `uri` a LiveView is handling.

  `handle_params/3` gives the *current* URL on every navigation, including a
  `push_navigate` within the live session — where the session's `atelier_path`
  has gone stale (it was set on the first HTTP load and never updates). Deriving
  the prefix from the session there yields a path one navigation behind, which
  duplicates the agent key in every link. This reads the real URL instead.
  """
  @spec prefix_from_uri(String.t(), non_neg_integer()) :: String.t()
  def prefix_from_uri(uri, drop) when is_binary(uri) and is_integer(drop),
    do: prefix(URI.parse(uri).path || "", drop)

  @doc "The agent index."
  @spec index(String.t()) :: String.t()
  def index(prefix), do: normalise(prefix)

  @doc "The form for authoring a new agent, optionally starting from another."
  @spec new_agent(String.t(), String.t() | nil) :: String.t()
  def new_agent(prefix, from \\ nil)
  def new_agent(prefix, nil), do: join(prefix, ["new"])
  def new_agent(prefix, from), do: join(prefix, ["new"]) <> "?from=" <> encode(from)

  @doc "One agent's detail page."
  @spec agent(String.t(), String.t()) :: String.t()
  def agent(prefix, key), do: join(prefix, [encode(key)])

  @doc "The tool catalog."
  @spec tools(String.t()) :: String.t()
  def tools(prefix), do: join(prefix, ["tools"])

  @doc "One tool."
  @spec tool(String.t(), String.t()) :: String.t()
  def tool(prefix, name), do: join(prefix, ["tools", encode(name)])

  @doc "The form for a new tool."
  @spec new_tool(String.t()) :: String.t()
  def new_tool(prefix), do: join(prefix, ["tools", "new"])

  @doc "The form for editing one tool's contract."
  @spec edit_tool(String.t(), String.t()) :: String.t()
  def edit_tool(prefix, name), do: join(prefix, ["tools", encode(name), "edit"])

  @doc "The environment browser."
  @spec environments(String.t()) :: String.t()
  def environments(prefix), do: join(prefix, ["environments"])

  @doc "This database as one downloadable bundle."
  @spec bundle(String.t()) :: String.t()
  def bundle(prefix), do: join(prefix, ["bundle.json"])

  @doc "One agent as a bundle, with the contracts it names."
  @spec agent_bundle(String.t(), String.t()) :: String.t()
  def agent_bundle(prefix, key), do: join(prefix, [encode(key), "bundle.json"])

  @doc "One composition as a bundle, with the agents its nodes pin."
  @spec composition_bundle(String.t(), String.t()) :: String.t()
  def composition_bundle(prefix, key),
    do: join(prefix, ["compositions", encode(key), "bundle.json"])

  @doc "The composition index."
  @spec compositions(String.t()) :: String.t()
  def compositions(prefix), do: join(prefix, ["compositions"])

  @doc "One composition."
  @spec composition(String.t(), String.t()) :: String.t()
  def composition(prefix, key), do: join(prefix, ["compositions", encode(key)])

  @doc "Composition runs, traced: every composition's, or one composition's."
  @spec composition_traces(String.t(), String.t() | nil) :: String.t()
  def composition_traces(prefix, key \\ nil)
  def composition_traces(prefix, nil), do: join(prefix, ["compositions", "traces"])

  def composition_traces(prefix, key),
    do: join(prefix, ["compositions", encode(key), "traces"])

  @doc "One composition run, node by node."
  @spec composition_trace(String.t(), String.t(), String.t()) :: String.t()
  def composition_trace(prefix, key, run_id),
    do: join(prefix, ["compositions", encode(key), "traces", run_id])

  @doc "A composition's draft: where its topology is edited."
  @spec composition_draft(String.t(), String.t()) :: String.t()
  def composition_draft(prefix, key),
    do: join(prefix, ["compositions", encode(key), "draft"])

  @doc "A composition's change requests."
  @spec composition_changes(String.t(), String.t()) :: String.t()
  def composition_changes(prefix, key),
    do: join(prefix, ["compositions", encode(key), "changes"])

  @doc "One of a composition's change requests."
  @spec composition_change(String.t(), String.t(), String.t()) :: String.t()
  def composition_change(prefix, key, id),
    do: join(prefix, ["compositions", encode(key), "changes", id])

  @doc """
  One agent's draft editor — the system prompt and the variables it references.

  The workspace's other screens hang off the agent rather than off this: they
  are about the same draft, not about the prompt.
  """
  @spec draft(String.t(), String.t()) :: String.t()
  def draft(prefix, key), do: join(prefix, [encode(key), "draft"])

  @doc "Every trace, across agents — the incident view."
  @spec traces(String.t()) :: String.t()
  def traces(prefix), do: join(prefix, ["traces"])

  @doc "One trace, on the cross-agent screen."
  @spec trace(String.t(), String.t()) :: String.t()
  def trace(prefix, id), do: join(prefix, ["traces", encode(id)])

  @doc "A trace's JSON export."
  @spec trace_export(String.t(), String.t()) :: String.t()
  def trace_export(prefix, id), do: join(prefix, ["traces", encode(id), "export.json"])

  @doc "An agent's traces — the canonical trace screen."
  @spec agent_traces(String.t(), String.t()) :: String.t()
  def agent_traces(prefix, key), do: join(prefix, [encode(key), "traces"])

  @doc "One of an agent's traces."
  @spec agent_trace(String.t(), String.t(), String.t()) :: String.t()
  def agent_trace(prefix, key, id), do: join(prefix, [encode(key), "traces", encode(id)])

  @doc """
  The draft editor with the run dialog open on one fixture — where a turn
  captured from a trace lands, ready to be run against the working copy.
  """
  @spec draft_with_fixture(String.t(), String.t(), String.t()) :: String.t()
  def draft_with_fixture(prefix, key, fixture_id),
    do: draft(prefix, key) <> "?fixture=" <> encode(fixture_id)

  @doc "Two of an agent's runs compared, as markdown."
  @spec runs_compare(String.t(), String.t(), String.t(), String.t()) :: String.t()
  def runs_compare(prefix, key, a, b),
    do: testing(prefix, :agent, key, ["runs", "compare.md"]) <> "?a=#{encode(a)}&b=#{encode(b)}"

  @doc "An agent's fixtures."
  @spec fixtures(String.t(), String.t()) :: String.t()
  def fixtures(prefix, key), do: testing(prefix, :agent, key, ["fixtures"])

  @doc "The form for building a new fixture."
  @spec new_fixture(String.t(), String.t()) :: String.t()
  def new_fixture(prefix, key), do: testing(prefix, :agent, key, ["fixtures", "new"])

  @doc "An agent's test cases."
  @spec cases(String.t(), String.t()) :: String.t()
  def cases(prefix, key), do: testing(prefix, :agent, key, ["cases"])

  @doc "An agent's runs and suite runs."
  @spec runs(String.t(), String.t()) :: String.t()
  def runs(prefix, key), do: testing(prefix, :agent, key, ["runs"])

  @doc """
  A testing screen for any subject.

  The three subjects share one set of screens, and their paths differ only in
  where the subject lives: `/:agent_key/fixtures`, `/tools/:name/fixtures`,
  `/compositions/:key/fixtures`. `segments` is the part after the subject —
  `["fixtures"]`, `["fixtures", "new"]`, `["cases", id, "edit"]`, `["runs"]`.
  """
  @spec testing(String.t(), :agent | :tool | :composition, String.t(), [String.t()]) :: String.t()
  def testing(prefix, kind, key, segments) do
    join(prefix, subject_segments(kind, key) ++ Enum.map(segments, &encode/1))
  end

  @doc "The subject's own page: the agent, the tool, or the composition."
  @spec subject(String.t(), :agent | :tool | :composition, String.t()) :: String.t()
  def subject(prefix, kind, key), do: join(prefix, subject_segments(kind, key))

  defp subject_segments(:agent, key), do: [encode(key)]
  defp subject_segments(:tool, name), do: ["tools", encode(name)]
  defp subject_segments(:composition, key), do: ["compositions", encode(key)]

  @doc "An agent's version history."
  @spec versions(String.t(), String.t()) :: String.t()
  def versions(prefix, key), do: join(prefix, [encode(key), "versions"])

  @doc "An agent's change requests."
  @spec changes(String.t(), String.t()) :: String.t()
  def changes(prefix, key), do: join(prefix, [encode(key), "changes"])

  @doc "One version of one agent."
  @spec version(String.t(), String.t(), integer()) :: String.t()
  def version(prefix, key, version),
    do: join(prefix, [encode(key), "versions", to_string(version)])

  defp join(prefix, segments), do: Enum.join([normalise(prefix) | segments], "/")

  defp normalise("/"), do: ""
  defp normalise(prefix), do: String.trim_trailing(prefix, "/")

  # Agent keys carry colons (`infra_build:run-plan`), which are legal in a path
  # segment but not obviously so — encoding removes the question.
  defp encode(key), do: URI.encode(key, &URI.char_unreserved?/1)
end

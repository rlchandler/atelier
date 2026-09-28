defmodule Atelier.Patterns.Pattern do
  @moduledoc """
  What a composition pattern is, as code.

  A pattern owns the *shape* of a composition and nothing else. It says which
  topologies are legal, turns the friendly thing a person authors into the
  nodes and edges the engine runs, describes a change in its own vocabulary,
  and names the events it emits. It does not run anything: gating, retry,
  claiming, recording and tracing belong to `Atelier.Engine`, implemented once.

  That division is why a pattern library is additive. A supervisor pattern is a
  validator and a normaliser, not another runner with its own half-correct idea
  of what approval means.

      config :atelier, patterns: [MyApp.Patterns.Swarm]

  The shipped patterns are registered already; a host adds its own.
  """

  @typedoc "A pattern's authored form — a chain's step list, a graph's nodes and edges."
  @type authored :: term()

  @doc "The name a composition stores and a person reads."
  @callback name() :: String.t()

  @doc "One line for the editor, saying what this shape is for."
  @callback description() :: String.t()

  @doc """
  Turn the authored form into a topology the engine can run.

  Where node ids are assigned to anything that does not have one, and where a
  pattern's conveniences become explicit edges.
  """
  @callback normalise(authored()) :: {:ok, map()} | {:error, String.t()}

  @doc """
  Whether this topology is legal *for this pattern*.

  `Atelier.Compositions.Topology.problems/2` already checks what is true of
  every topology — dangling edges, write conflicts, unfed reads. This adds what
  is true only of this shape: a chain's nodes form a line, a router has exactly
  one node with out-edges.
  """
  @callback validate(map()) :: :ok | {:error, [String.t()]}

  @doc "What changed between two topologies, in this pattern's own words."
  @callback diff(map(), map()) :: [String.t()]

  @doc "Events this pattern emits beyond the engine's own, for a driver to handle."
  @callback events() :: [atom()]

  @doc """
  A stored topology, back in the authored form. The inverse of `normalise/1`.

  What the editor reads. A pattern that does not implement it has no editor,
  and its compositions are read-only in the builder — which is the honest
  answer for a pattern nobody has written a screen for yet.
  """
  @callback authored(map()) :: authored()

  @doc """
  Apply one change to the authored form.

  The four the draft screen knows are `:add` (`agent_key`, `label`),
  `:remove` (`position`), `:move` (`position`, `direction`) and `:settings`
  (`position`, plus the form's own fields). A pattern answers the ones that
  mean something for its shape and returns the authored form unchanged for the
  rest, because a screen offering an operation a pattern ignores is better than
  a screen that crashes on one.
  """
  @callback edit(authored(), operation :: atom(), params :: map()) :: authored()

  @doc """
  The settings a node's form offers, in order.

  Each is `%{key:, label:, type:, options:, hint:}` — `type` is `:text`,
  `:select` or `:number`, and `options` is a list of `{value, label}` for a
  select. The screen renders what it is given, so a pattern with a setting of
  its own does not need a screen of its own.
  """
  @callback settings() :: [map()]

  @optional_callbacks diff: 2, events: 0, authored: 1, edit: 3, settings: 0
end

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

  @optional_callbacks diff: 2, events: 0
end

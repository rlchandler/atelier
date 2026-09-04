defmodule Atelier.Migrations.V12 do
  @moduledoc """
  What a tool takes, and what it gives back.

  A contract carried `input_schema` — JSON Schema, which is what the model is
  shown — and nothing about the result. That made the more consequential half
  undocumented: an agent's behaviour turns on what comes *back* from a tool far
  more than on what went in, and "what does this return" was answerable only by
  reading the Elixir.

  Two columns:

    * `inputs` — the arguments, authored as a readable list rather than a schema.
      `input_schema` is derived from it and keeps saying exactly what it said
      before, so nothing downstream changes.
    * `output` — the shape of the result, so a reviewer can see it, an experiment
      can assert against it, and an implementation can be *checked* against it.

  No backfill, deliberately. `Atelier.Schema.ToolContract.variables/1`
  recovers the list from a flat `input_schema` on read, so a contract written
  before this reads the same as one written after and no row had to be rewritten
  to make it so. A schema with nesting yields no variables rather than being
  flattened into something that would round-trip differently than it arrived.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_tool_contracts, prefix: prefix) do
      add(:inputs, :map, default: "[]")
      add(:output, :map)
    end
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_tool_contracts, prefix: prefix) do
      remove(:inputs)
      remove(:output)
    end
  end
end

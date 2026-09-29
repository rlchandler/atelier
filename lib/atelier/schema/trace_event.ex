defmodule Atelier.Schema.TraceEvent do
  @moduledoc """
  One captured moment in a trace, ordered by the Collector-assigned `seq`.

  ## Types

    * `trace_started` / `state_before` / `state_after` — serialized state snapshots
    * `llm_message` — a model message, for the timeline (cheap, already rendered)
    * `llm_interaction` — **the unit of replay**: a complete, self-contained
      request (provider, model, params, system prompt, messages, tool schemas)
      paired with its response. Everything a fixture and a run need.
    * `tool_call` / `tool_result` / `tool_error` — tool I/O, with arguments and results
    * `token_usage` / `error`

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  # `Atelier.Traces.Payload` is where the format is written down, including
  # what each of these carries. Read from there so the two cannot disagree.
  @types Atelier.Traces.Payload.types()

  schema "atelier_events" do
    field(:trace_id, :binary_id)
    field(:seq, :integer)
    field(:type, :string)
    field(:payload, :map, default: %{})

    timestamps(@timestamps_opts)
  end

  @doc "The full set of valid event types."
  def types, do: @types

  @doc false
  def changeset(event, attrs) do
    event
    |> cast(attrs, [:trace_id, :seq, :type, :payload])
    |> validate_required([:trace_id, :seq, :type])
    |> validate_inclusion(:type, @types)
  end

  @type t :: %__MODULE__{}
end

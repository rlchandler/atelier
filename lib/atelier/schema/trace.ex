defmodule Atelier.Schema.Trace do
  @moduledoc """
  One agent session: everything a single agent did, from construction to the
  last model turn.

  `id` is the trace id the capture middleware generates at `init/1` and
  stamps on every event, so events can be written before (or without) the
  parent row existing — the Collector upserts this row as it goes.

  The correlation fields are the host's declaration (`config :atelier, correlation:`),
  read at compile time so they are ordinary Ecto fields: changing the
  declaration means recompiling the library beside its migration. They carry
  no foreign keys on purpose: a trace has to outlive the conversation or run
  it describes, and must never block their deletion.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  @statuses ~w(running completed error)

  @correlation :atelier
               |> Application.compile_env(:correlation, [])
               |> Atelier.Correlation.normalise!()

  schema "atelier_traces" do
    field(:agent_id, :string)
    field(:agent_key, :string)
    field(:agent_version_id, :binary_id)
    field(:kind, :string)

    field(:model, :string)
    field(:provider, :string)
    field(:status, :string, default: "running")
    field(:started_at, :utc_datetime_usec)
    field(:ended_at, :utc_datetime_usec)

    field(:event_count, :integer, default: 0)
    field(:tool_call_count, :integer, default: 0)
    field(:interaction_count, :integer, default: 0)
    field(:dropped_count, :integer, default: 0)
    field(:token_usage, :map, default: %{})
    field(:error, :string)
    field(:final_state, :map)

    field(:delegated, :boolean, default: false)
    field(:parent_trace_id, :binary_id)
    field(:delegation_call_id, :string)

    # A chain step's trace: the run it belongs to, and which step it was.
    field(:chain_run_id, :binary_id)
    field(:step_run_id, :binary_id)
    field(:step_position, :integer)
    field(:step_name, :string)

    # As on `Atelier.Schema.Run`. `node_label` is copied rather than joined, so
    # a trace stays readable after the node is relabelled or its composition
    # version is gone.
    field(:composition_run_id, :binary_id)
    field(:node_id, :string)
    field(:iteration, :integer)
    field(:node_label, :string)

    for %{name: name, field_type: type} <- @correlation do
      field(name, type)
    end

    has_many(:events, Atelier.Schema.TraceEvent, foreign_key: :trace_id)

    timestamps(type: :utc_datetime_usec)
  end

  @castable [
              :id,
              :agent_id,
              :agent_key,
              :agent_version_id,
              :kind,
              :model,
              :provider,
              :status,
              :started_at,
              :ended_at,
              :event_count,
              :tool_call_count,
              :interaction_count,
              :dropped_count,
              :token_usage,
              :error,
              :final_state,
              :delegated,
              :parent_trace_id,
              :delegation_call_id,
              :chain_run_id,
              :step_run_id,
              :step_position,
              :composition_run_id,
              :node_id,
              :iteration,
              :node_label,
              :step_name
            ] ++ Enum.map(@correlation, & &1.name)

  @doc false
  def changeset(trace, attrs) do
    trace
    |> cast(attrs, @castable)
    |> validate_required([:id, :agent_id, :kind, :status])
    |> validate_inclusion(:status, @statuses)
  end

  @doc "The declared correlation fields this schema carries."
  def correlation_fields, do: @correlation

  @doc "Wall-clock duration in milliseconds, or nil while still running."
  @spec duration_ms(t()) :: integer() | nil
  def duration_ms(%__MODULE__{started_at: %DateTime{} = start, ended_at: %DateTime{} = stop}) do
    DateTime.diff(stop, start, :millisecond)
  end

  def duration_ms(_), do: nil

  def statuses, do: @statuses

  @type t :: %__MODULE__{}
end

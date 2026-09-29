defmodule Atelier.Test.ObservabilityCase do
  @moduledoc """
  For a test that needs capture on. It defaults off, as it does in a host's
  production, and whatever a test switches on is reset afterwards.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Atelier.Test.ObservabilityCase
    end
  end

  setup do
    on_exit(&Atelier.reset_observability/0)
    :ok
  end

  @doc "Switch capture (or any library switch) on for this test."
  def enable_observability(switches \\ [:capture]) do
    Enum.each(switches, &Atelier.set_observability(&1, true))
    :ok
  end

  @doc "A minimal captured `llm_interaction` payload, shaped like the real thing."
  defdelegate interaction_payload(overrides \\ %{}), to: Atelier.Test

  @doc "Append a raw event to an existing trace."
  def insert_event(trace_id, seq, type, payload),
    do: Atelier.Test.insert_trace_event(trace_id, seq, type, payload)

  @doc "Insert a trace with one `llm_interaction` event; returns `{trace, event}`."
  defdelegate captured_interaction(attrs \\ %{}), to: Atelier.Test
end

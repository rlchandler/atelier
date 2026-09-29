defmodule Atelier.Tests.Cassette do
  @moduledoc """
  Recorded provider responses, so a suite can run for free and deterministically.

  This is what makes a growing library affordable. Without it, every case added
  raises the per-commit bill forever, and the suite gets quietly disabled the
  first time somebody reads the invoice. With it, the structural, budget,
  textual, and snapshot assertions run against a recording — no provider call, no
  API key in CI, the same answer every time.

  ## Staleness, and the one dishonest failure mode

  A cassette recorded against a model we no longer call is testing history. So
  each records the model and the moment it was captured, and freshness is checked
  against a configurable cadence (`Config.cassette_cadence/0`, default weekly). A
  model-spec change invalidates immediately, regardless of cadence.

  The important rule is what happens when a re-record **changes an assertion's
  outcome**. That is not a cassette update; it is a finding. Auto-accepting it
  would let a real behavioural regression be absorbed as routine maintenance,
  which is the single failure that would make this whole mechanism dishonest. So
  the new recording is held, the case is flagged, and a person decides.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Config
  alias Atelier.Schema.Run
  alias Atelier.Schema.TestCase
  alias Atelier.Actor
  alias Atelier.Tests
  alias Atelier.Tests.Assertion

  @doc "Whether a case can run without touching a provider."
  @spec playable?(TestCase.t()) :: boolean()
  def playable?(%TestCase{cassette: cassette}) when is_map(cassette), do: map_size(cassette) > 0
  def playable?(%TestCase{}), do: false

  @doc """
  A run built from the recording rather than from a provider.

  Shaped exactly like a real run, so every assertion evaluates against the same
  structure whether the answer came from a recording or a request.
  """
  @spec play(TestCase.t()) :: Run.t()
  def play(%TestCase{cassette: cassette} = test_case) do
    %Run{
      agent_id: test_case.agent_id,
      fixture_id: test_case.fixture_id,
      status: cassette["status"] || "completed",
      response: cassette["response"] || %{},
      token_usage: cassette["token_usage"] || %{},
      latency_ms: cassette["latency_ms"],
      request: cassette["request"] || %{},
      # The whole execution, so a multi-turn agent stays coverable in CI without
      # keys or side effects. A single-turn cassette would have meant the agents
      # most worth regression-testing were exactly the ones the suite could not
      # cover — and `tool_called` would have had nothing to read.
      execution: cassette["execution"],
      mode: cassette["mode"] || "replay"
    }
  end

  @doc """
  Whether a cassette is too old, or was recorded against a different model.

  A model change invalidates immediately: cadence is about drift behind a stable
  model id, and a different model is not drift, it is a different thing.
  """
  @spec stale?(TestCase.t(), String.t() | nil) :: boolean()
  def stale?(%TestCase{cassette: nil}, _model), do: true

  def stale?(%TestCase{} = test_case, model) do
    model_changed?(test_case, model) or past_cadence?(test_case)
  end

  defp model_changed?(%TestCase{cassette_model: recorded}, model) do
    is_binary(model) and is_binary(recorded) and recorded != model
  end

  defp past_cadence?(%TestCase{cassette_recorded_at: nil}), do: true

  defp past_cadence?(%TestCase{cassette_recorded_at: at}) do
    case Config.cassette_cadence() do
      :manual -> false
      cadence -> DateTime.diff(DateTime.utc_now(), at, :second) > seconds(cadence)
    end
  end

  defp seconds(:nightly), do: 86_400
  defp seconds(:weekly), do: 7 * 86_400
  defp seconds(:monthly), do: 30 * 86_400
  defp seconds(_other), do: 7 * 86_400

  @doc """
  Record `run` against `test_case`.

  A first recording is simply stored. A re-recording that leaves every assertion
  with the same outcome replaces the old one quietly. A re-recording that
  **changes** an outcome is held for review instead — the case keeps its previous
  cassette, and a person is told which assertion moved and how.

  Recording follows a run, so it writes as whoever the run was for. A scheduled
  re-record with nobody behind it passes `Atelier.Actor.system/0`.
  """
  @spec record(TestCase.t(), Run.t(), Actor.t()) ::
          {:ok, TestCase.t()} | {:review, TestCase.t(), map()} | {:error, term()}
  def record(%TestCase{} = test_case, %Run{} = run, %Actor{} = actor) do
    recording = %{
      "status" => run.status,
      "response" => run.response || %{},
      "token_usage" => run.token_usage || %{},
      "latency_ms" => run.latency_ms,
      "request" => run.request || %{},
      "execution" => run.execution,
      "mode" => run.mode
    }

    model = get_in(run.request, ["model"])

    case outcome_shift(test_case, run) do
      nil ->
        Tests.update(
          test_case,
          %{
            cassette: recording,
            cassette_model: model,
            cassette_recorded_at: DateTime.utc_now(),
            cassette_pending_review: false,
            cassette_pending_detail: nil
          },
          actor
        )

      shift ->
        {:ok, flagged} =
          Tests.update(
            test_case,
            %{
              cassette_pending_review: true,
              cassette_pending_detail: shift.detail
            },
            actor
          )

        {:review, flagged, shift}
    end
  end

  @doc """
  Accept a held re-recording, having looked at it.

  Deliberately a separate, explicit act. The whole point of holding it is that
  somebody decides.
  """
  @spec approve(TestCase.t(), Run.t(), Actor.t()) :: {:ok, TestCase.t()} | {:error, term()}
  def approve(%TestCase{} = test_case, %Run{} = run, %Actor{} = actor) do
    Tests.update(
      test_case,
      %{
        cassette: %{
          "status" => run.status,
          "response" => run.response || %{},
          "execution" => run.execution,
          "mode" => run.mode,
          "token_usage" => run.token_usage || %{},
          "latency_ms" => run.latency_ms,
          "request" => run.request || %{}
        },
        cassette_model: get_in(run.request, ["model"]),
        cassette_recorded_at: DateTime.utc_now(),
        cassette_pending_review: false,
        cassette_pending_detail: nil
      },
      actor
    )
  end

  # Which assertions answer differently against the new recording than the old.
  defp outcome_shift(%TestCase{cassette: nil}, _run), do: nil

  defp outcome_shift(%TestCase{} = test_case, run) do
    old = evaluate(test_case, play(test_case))
    new = evaluate(test_case, run)

    moved =
      for {before_result, after_result} <- Enum.zip(old, new),
          before_result["outcome"] != after_result["outcome"],
          do:
            "#{before_result["tier"]}/#{before_result["kind"]}: #{before_result["outcome"]} → #{after_result["outcome"]}"

    if moved == [] do
      nil
    else
      %{
        detail: Enum.join(moved, "; "),
        moved: moved,
        was: old,
        now: new
      }
    end
  end

  defp evaluate(test_case, run), do: Enum.map(test_case.assertions, &Assertion.evaluate(&1, run))
end

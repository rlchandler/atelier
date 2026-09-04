defmodule Atelier.Migrations.V8 do
  @moduledoc """
  Cassettes: recorded provider responses, so a suite can run for free.

  Without them, every case added raises the per-commit bill forever, and the
  suite gets quietly disabled the first time somebody reads the invoice. With
  them, the deterministic assertions run against a recording — no provider call,
  no API key in CI, and the same answer every time.

  The trade is staleness: a cassette recorded against a model we no longer call
  is testing history. So each records the model and the moment it was captured,
  and a re-record that *changes an assertion's outcome* is surfaced as a finding
  rather than absorbed as maintenance — the one failure mode that would make the
  whole mechanism dishonest.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_test_cases, prefix: prefix) do
      add(:cassette, :map)
      add(:cassette_model, :string)
      add(:cassette_recorded_at, :utc_datetime_usec)
      # Set when a re-record changed an assertion's outcome. Blocks the cassette
      # from being trusted until a person looks at the diff.
      add(:cassette_pending_review, :boolean, null: false, default: false)
      add(:cassette_pending_detail, :text)
    end
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:agent_builder_test_cases, prefix: prefix) do
      remove(:cassette)
      remove(:cassette_model)
      remove(:cassette_recorded_at)
      remove(:cassette_pending_review)
      remove(:cassette_pending_detail)
    end
  end
end

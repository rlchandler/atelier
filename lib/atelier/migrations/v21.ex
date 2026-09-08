defmodule Atelier.Migrations.V21 do
  @moduledoc """
  Locked middleware goes.

  A locked contract said a published definition could not omit it, and it
  existed for one entry: the capture middleware, so that "observability must
  always run" was enforced rather than remembered. The runtime now adds that
  to every agent it builds, so a definition cannot leave it out — and the
  flag guarded nothing while refusing every definition written before the
  convention, for a choice its author never made.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Migration

  @doc false
  def up(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:atelier_middleware_contracts, prefix: prefix) do
      remove(:locked)
    end
  end

  @doc false
  def down(opts \\ []) do
    prefix = Keyword.get(opts, :prefix)

    alter table(:atelier_middleware_contracts, prefix: prefix) do
      add(:locked, :boolean, null: false, default: false)
    end
  end
end

defmodule HelloAgent.Repo.Migrations.AddAtelier do
  use Ecto.Migration

  def up, do: Atelier.migrate(to: 24)
  def down, do: Atelier.migrate(down_to: 0)
end

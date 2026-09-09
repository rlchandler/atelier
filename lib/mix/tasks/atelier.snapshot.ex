defmodule Mix.Tasks.Atelier.Snapshot do
  @shortdoc "Write this database's agents, chains and contracts as one bundle"

  @moduledoc """
  Freeze what is in the database as a bundle.

      mix atelier.snapshot --out priv/repo/seeds/atelier_initial.json
      mix atelier.snapshot --out backup.json --agents

  Two things a bundle is for, and they want opposite habits:

    * **An initial import**, read by a migration. Write it **once** and never
      regenerate it. Two people setting up months apart would otherwise build
      different databases from the same commit, which is the failure the
      migration exists to prevent.
    * **A backup**, taken as often as you like.

  Sections default to everything. Naming any (`--agents`, `--chains`,
  `--tools`, `--middleware`, `--cases`) takes only those, because one agent
  travelling on its own is a first-class thing.
  """

  use Mix.Task

  @sections ~w(agents chains tools middleware cases)a

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} =
      OptionParser.parse!(argv,
        strict: [out: :string, label: :string] ++ Enum.map(@sections, &{&1, :boolean})
      )

    Mix.Task.run("app.start")

    bundle =
      Atelier.export_bundle(
        Keyword.take(opts, [:label | @sections]) ++ [environment: to_string(Mix.env())]
      )

    case Keyword.get(opts, :out) do
      nil ->
        IO.puts(bundle)

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, bundle)
        Mix.shell().info("wrote #{path} (#{byte_size(bundle)} bytes)")
    end
  end
end

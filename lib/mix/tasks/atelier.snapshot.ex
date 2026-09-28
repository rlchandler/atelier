defmodule Mix.Tasks.Atelier.Snapshot do
  @shortdoc "Write this database's agents, compositions and contracts as one bundle"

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

  Sections default to everything. Naming any (`--agents`, `--compositions`,
  `--tools`, `--middleware`, `--cases`) takes only those; naming one with
  `--no-` takes everything else.

  ## One agent, or one composition

      mix atelier.snapshot --agent support:triage --out triage.json
      mix atelier.snapshot --composition infra_build --out composition.json

  Both repeat, and both may be combined. One agent travelling on its own is a
  first-class thing — "send me your triage agent" and "restore everything" are
  the same operation at different sizes.

  `--composition` brings the agents its nodes name, at the **version each node
  pinned**: a composition that arrived without them would land as nodes pointing
  at nothing, and one that arrived with whatever is live now is not the
  composition that was running. `--composition KEY --no-agents` takes the
  arrangement alone, for a target you know already has the agents.

  A key filter also narrows the tool and middleware contracts to the ones the
  chosen definitions name, and the cases to the ones belonging to what
  travelled. A definition whose contracts stayed behind imports fine and then
  cannot be published, which is a worse place to find out.
  """

  use Mix.Task

  @sections ~w(agents compositions tools middleware cases)a

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} =
      OptionParser.parse!(argv,
        strict:
          [out: :string, label: :string, agent: :keep, composition: :keep] ++
            Enum.map(@sections, &{&1, :boolean})
      )

    Mix.Task.run("app.start")

    bundle =
      Atelier.export_bundle(
        Keyword.take(opts, [:label | @sections]) ++
          keys(opts, :agent) ++
          keys(opts, :composition) ++
          [environment: to_string(Mix.env())]
      )

    case Keyword.get(opts, :out) do
      nil ->
        IO.puts(bundle)

      path ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, bundle)
        Mix.shell().info("wrote #{path} (#{byte_size(bundle)} bytes)")
        describe(bundle)
    end
  end

  # `:keep` collects repeats as separate entries; the reader wants one list.
  defp keys(opts, name) do
    case Keyword.get_values(opts, name) do
      [] -> []
      values -> [{name, values}]
    end
  end

  # What actually went in, because "--agent typo" writes a valid empty bundle
  # and a file that is quietly about nothing is the failure worth catching here.
  defp describe(bundle) do
    case Atelier.decode_export(bundle) do
      {:ok, decoded} ->
        counts =
          for section <- ~w(agents compositions tools middleware cases),
              items = decoded[section],
              is_list(items) and items != [],
              do: "#{length(items)} #{section}"

        case counts do
          [] -> Mix.shell().error("  it is empty — nothing matched")
          counts -> Mix.shell().info("  " <> Enum.join(counts, ", "))
        end

      _ ->
        :ok
    end
  end
end

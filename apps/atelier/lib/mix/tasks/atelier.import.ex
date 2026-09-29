defmodule Mix.Tasks.Atelier.Import do
  @shortdoc "Read a bundle into this database"

  @moduledoc """
  Import a bundle written by `mix atelier.snapshot` or `Atelier.bundle/2`.

      mix atelier.import backup.json
      mix atelier.import staging.json --on-conflict draft

  `--on-conflict skip` (the default) leaves an agent this database already has
  alone and says which were skipped, so restoring a backup cannot quietly
  rewrite what production is running. `--on-conflict draft` lands the incoming
  definition as a draft on the existing agent instead — what promoting from
  another environment wants, and the same restraint a transfer over the network
  already applies. An agent someone already has a draft open on is left alone
  under `skip`; under `draft` the incoming definition becomes the open draft and
  is reported separately, since a person had work open. What it replaces stays
  in the agent's history as a draft version nobody points at, so it is
  recoverable rather than gone.

  Neither publishes. A change reaches production through a change request,
  however it arrived.
  """

  use Mix.Task

  @impl Mix.Task
  def run(argv) do
    {opts, rest} = OptionParser.parse!(argv, strict: [on_conflict: :string])

    path =
      case rest do
        [path] -> path
        _ -> Mix.raise("usage: mix atelier.import FILE [--on-conflict skip|draft]")
      end

    Mix.Task.run("app.start")

    on_conflict =
      case Keyword.get(opts, :on_conflict, "skip") do
        "draft" -> :draft
        "skip" -> :skip
        other -> Mix.raise("--on-conflict is skip or draft, not #{inspect(other)}")
      end

    case Atelier.import_bundle(File.read!(path), on_conflict: on_conflict) do
      {:ok, result} -> report(result)
      {:error, reason} -> Mix.raise(explain(reason))
    end
  end

  defp report(result) do
    say("wrote", result.written)
    say("landed as drafts", result.drafted)
    say("skipped, already here", result.skipped)
    say("landed as drafts, replacing one already open", result.replaced)

    if Enum.all?(Map.values(result), &(&1 == [])),
      do: Mix.shell().info("the bundle was empty")
  end

  defp say(_label, []), do: :ok
  defp say(label, names), do: Mix.shell().info("#{label}: #{Enum.join(names, ", ")}")

  defp explain({:unsupported_format, found, known}),
    do: "this bundle is format v#{found}; this build of Atelier reads up to v#{known}"

  defp explain(:not_a_bundle), do: "that file is not an Atelier bundle"
  defp explain({:unreadable, _}), do: "that file is not valid JSON"
  defp explain(other), do: inspect(other)
end

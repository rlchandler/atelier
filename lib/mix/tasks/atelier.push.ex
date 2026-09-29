defmodule Mix.Tasks.Atelier.Push do
  @shortdoc "Push agent definitions to another environment"

  @moduledoc """
  Push a local definition to a registered environment, where it lands as a draft.

      mix atelier.push --to staging --agent conversation
      mix atelier.push --to staging --agent conversation --version 3

  It lands as a draft **there**, and going live requires someone logging into
  that environment and getting a change request approved. There is no
  remote-publish call and this task cannot invent one: the wire needs no
  authorization model precisely because nothing on it can reach production.

  A peer marked read-only refuses pushes — which is how production stays
  readable by everyone without being litterable by anyone.

  ## Options

    * `--to` — the registered environment to push to (required)
    * `--agent` — the agent key to push (required)
    * `--version` — a specific published version rather than what is live

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  alias Atelier.Environments
  alias Atelier.Transfer.Client

  @switches [to: :string, agent: :string, version: :integer]

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.start")
    {opts, _rest, _invalid} = OptionParser.parse(argv, switches: @switches)

    name = opts[:to] || Mix.raise("--to is required")
    key = opts[:agent] || Mix.raise("--agent is required")

    environment =
      Environments.get(name) || Mix.raise("no environment registered as #{inspect(name)}")

    case Client.push(environment, key, version: opts[:version]) do
      {:ok, body} ->
        Mix.shell().info("Landed #{key} on #{name} as #{body["status"]} v#{body["version"]}.")

        if body["alongside_existing"] do
          Mix.shell().info("Something was already open there — this landed alongside it.")
        end

        for finding <- body["findings"] || [] do
          Mix.shell().info("  note: #{finding["detail"]}")
        end

        Mix.shell().info("It is a draft. Somebody there has to approve it before it ships.")

      {:error, :read_only_peer} ->
        Mix.raise("#{name} is registered read-only — it can be pulled from, not pushed to")

      {:error, reason} ->
        Mix.raise("push failed: #{inspect(reason)}")
    end
  end
end

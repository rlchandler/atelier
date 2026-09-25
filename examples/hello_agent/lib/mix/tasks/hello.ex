defmodule Mix.Tasks.Hello do
  @shortdoc "Greet somebody through the hello agent"
  @moduledoc """
  Runs the `hello` agent against a real provider.

      mix hello Ada                    # with config/dev_local.exs holding the key
      GROK_API_KEY=... mix hello Ada   # or from the environment
  """

  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("app.start")
    name = List.first(args) || "world"

    result = HelloAgent.greet(name)

    # Capture is buffered; a task that exits straight after running the agent
    # would leave its trace half-written.
    Atelier.flush_traces()

    case result do
      {:ok, reply} -> Mix.shell().info(reply)
      {:error, reason} -> Mix.raise("the agent failed: #{inspect(reason)}")
    end
  end
end

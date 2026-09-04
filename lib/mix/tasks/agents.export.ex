defmodule Mix.Tasks.Agents.Export do
  @shortdoc "Deprecated: use mix atelier.export"

  @moduledoc """
  Deprecated. Use `mix atelier.export`.

  A task namespace is the one part of a package that lands in a shared global
  namespace, so it should carry the package's name. `agents.*` belonged to
  nobody: an application with its own notion of agents — which is most
  applications that would want this library — has every reason to define
  `mix agents.list`, and could not.

  This shim runs the new task and stays for one release. Update whatever calls
  it, including anything in CI, which is the caller a rename like this cannot
  see.
  """
  @moduledoc deprecated: "Use mix atelier.export instead"

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.shell().info([
      :yellow,
      "mix agents.export is deprecated; use mix atelier.export",
      :reset
    ])

    Mix.Task.run("atelier.export", args)
  end
end

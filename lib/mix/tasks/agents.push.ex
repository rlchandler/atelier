defmodule Mix.Tasks.Agents.Push do
  @shortdoc "Deprecated: use mix atelier.push"

  @moduledoc """
  Deprecated. Use `mix atelier.push`.

  A task namespace is the one part of a package that lands in a shared global
  namespace, so it should carry the package's name. `agents.*` belonged to
  nobody: an application with its own notion of agents — which is most
  applications that would want this library — has every reason to define
  `mix agents.list`, and could not.

  This shim runs the new task and stays for one release. Update whatever calls
  it, including anything in CI, which is the caller a rename like this cannot
  see.
  """
  @moduledoc deprecated: "Use mix atelier.push instead"

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.shell().info([
      :yellow,
      "mix agents.push is deprecated; use mix atelier.push",
      :reset
    ])

    Mix.Task.run("atelier.push", args)
  end
end

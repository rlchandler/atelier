defmodule Mix.Tasks.Agents.Test do
  @shortdoc "Deprecated: use mix atelier.test"

  @moduledoc """
  Deprecated. Use `mix atelier.test`.

  A task namespace is the one part of a package that lands in a shared global
  namespace, so it should carry the package's name. `agents.*` belonged to
  nobody: an application with its own notion of agents — which is most
  applications that would want this library — has every reason to define
  `mix agents.list`, and could not.

  This shim runs the new task and stays for one release. Update whatever calls
  it, including anything in CI, which is the caller a rename like this cannot
  see.
  """
  @moduledoc deprecated: "Use mix atelier.test instead"

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.shell().info([
      :yellow,
      "mix agents.test is deprecated; use mix atelier.test",
      :reset
    ])

    Mix.Task.run("atelier.test", args)
  end
end

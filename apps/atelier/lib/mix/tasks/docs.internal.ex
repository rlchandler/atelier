defmodule Mix.Tasks.Docs.Internal do
  @shortdoc "Build documentation for every module, including the internals"

  @moduledoc """
  Build the unfiltered docs, for people working on this library.

      mix docs.internal

  `mix docs` publishes the public API — one facade, five behaviours, a handful
  of names a host writes. That is the right thing for a consumer and the wrong
  thing for a maintainer, because in this library the moduledocs are the most
  valuable thing in the source: almost every one explains why the module exists
  and what it refuses to do.

  So the internals are **filtered, not annotated**. `@moduledoc false` would have
  been the obvious move and is the wrong tool — ExDoc excludes such a module
  always, `:filter_modules` cannot bring it back, and the prose would be gone
  from the generated docs for everybody including us. Filtering keeps both sets
  available from one source.

  Output lands in `doc/internal`, so it does not overwrite the published set.

  One doc set covers all four packages, so this runs `mix docs` from the
  umbrella root rather than from whichever package it was invoked in — a build
  from inside one package would document a quarter of the library and look like
  it had succeeded.

  This ships rather than being a local convenience: a consumer debugging the
  library can build and read its internals instead of cloning it.

  Internal. The public API is `Atelier`.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    # A subprocess rather than setting the variable and calling the task
    # in-process: Mix caches the project config at push time, so `docs/0` has
    # already been evaluated by the time this task runs. A fresh `mix` sees the
    # variable while its own config is still being built.
    {_output, status} =
      System.cmd("mix", ["docs" | args],
        cd: umbrella_root(),
        env: [{"ATELIER_INTERNAL_DOCS", "1"}],
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    if status != 0, do: Mix.raise("mix docs failed with exit status #{status}")
  end

  # `Mix.Project.config[:build_path]` points at the umbrella's `_build` from
  # inside an app, which is the one path that knows where the root is without
  # this task having to count directories.
  defp umbrella_root do
    case Mix.Project.umbrella?() do
      true -> File.cwd!()
      false -> Mix.Project.config() |> Keyword.fetch!(:build_path) |> Path.dirname()
    end
  end
end

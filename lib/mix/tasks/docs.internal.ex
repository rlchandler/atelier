defmodule Mix.Tasks.Docs.Internal do
  @shortdoc "Build documentation for every module, including the internals"

  @moduledoc """
  Build the unfiltered docs, for people working on this library.

      mix docs.internal

  `mix docs` publishes the public API — one facade, the behaviours, the records,
  a handful of names a host writes. That is the right thing for a consumer and
  the wrong thing for a maintainer, because in this library the moduledocs are
  the most valuable thing in the source: almost every one explains why the
  module exists and what it refuses to do.

  So the internals are **filtered, not annotated**. `@moduledoc false` would have
  been the obvious move and is the wrong tool — ExDoc excludes such a module
  always, `:filter_modules` cannot bring it back, and the prose would be gone
  from the generated docs for everybody including us. Filtering keeps both sets
  available from one source.

  Output lands in `doc/internal`, so it does not overwrite the published set.

  This builds one package: the one you are standing in. The library is five
  repositories now, each with its own doc set, and this task ships from here so
  the other four get it as a dependency rather than each writing it out.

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
        env: [{"ATELIER_INTERNAL_DOCS", "1"}],
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    if status != 0, do: Mix.raise("mix docs failed with exit status #{status}")
  end
end

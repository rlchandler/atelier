defmodule Atelier.Tripwire do
  @moduledoc """
  A Repo that refuses every call that did not come through `Atelier.Store`.

  The proof that the run path is portable: a runner in a sandbox has no Repo at
  all, so any module on the run path that still reaches for one works here and
  breaks there. Swap `Atelier.Tripwire.Repo` and `Atelier.Tripwire.Store` in,
  run the path, and every call that went around the store is recorded with
  where it came from.
  """

  @flag :atelier_tripwire_through_store

  @doc "Start recording violations; call from a test before swapping config in."
  def start do
    case Agent.start(fn -> [] end, name: __MODULE__) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> Agent.update(__MODULE__, fn _ -> [] end)
    end
  end

  @doc "Every call that went around the store, newest first."
  def violations, do: Agent.get(__MODULE__, & &1)

  @doc false
  def through_store(fun) do
    previous = Process.get(@flag)
    Process.put(@flag, true)

    try do
      fun.()
    after
      Process.put(@flag, previous)
    end
  end

  @doc false
  def check!(function) do
    unless Process.get(@flag) do
      {:current_stacktrace, [_ | frames]} = Process.info(self(), :current_stacktrace)

      caller =
        frames
        |> Enum.map(&Exception.format_stacktrace_entry/1)
        |> Enum.reject(&(&1 =~ "Atelier.Tripwire"))
        |> Enum.take(4)

      Agent.update(__MODULE__, &[{function, caller} | &1])
    end

    :ok
  end

  defmodule Repo do
    @moduledoc false

    for {name, arity} <- [
          all: 1,
          all: 2,
          one: 1,
          one: 2,
          get: 2,
          get: 3,
          get_by: 2,
          get_by: 3,
          insert: 1,
          insert: 2,
          insert!: 1,
          insert!: 2,
          update: 1,
          update: 2,
          update!: 1,
          update!: 2,
          insert_or_update!: 1,
          insert_or_update!: 2,
          insert_all: 2,
          insert_all: 3,
          update_all: 2,
          update_all: 3,
          delete: 1,
          delete: 2,
          delete_all: 1,
          delete_all: 2,
          exists?: 1,
          exists?: 2,
          aggregate: 2,
          aggregate: 3,
          aggregate: 4,
          preload: 2,
          preload: 3,
          transaction: 1,
          transaction: 2,
          rollback: 1,
          query: 1,
          query: 2,
          query: 3
        ] do
      args = Macro.generate_arguments(arity, __MODULE__)

      def unquote(name)(unquote_splicing(args)) do
        Atelier.Tripwire.check!(unquote(name))
        Atelier.TestRepo.unquote(name)(unquote_splicing(args))
      end
    end

    def checkout(fun), do: Atelier.TestRepo.checkout(fun)
    def get_dynamic_repo, do: Atelier.TestRepo.get_dynamic_repo()
    def config, do: Atelier.TestRepo.config()
    def __adapter__, do: Atelier.TestRepo.__adapter__()
  end

  defmodule Store do
    @moduledoc false
    @behaviour Atelier.Store

    for {name, arity} <- Atelier.Store.behaviour_info(:callbacks) do
      args = Macro.generate_arguments(arity, __MODULE__)

      @impl true
      def unquote(name)(unquote_splicing(args)) do
        Atelier.Tripwire.through_store(fn ->
          Atelier.Store.Ecto.unquote(name)(unquote_splicing(args))
        end)
      end
    end
  end
end

defmodule Atelier.Test.Tree do
  @moduledoc """
  Stand up what a host's supervision tree would, once per BEAM.

  The repo and the pubsub come from config, because each repository's suite
  configures its own — the packages are separate now, and one of them naming
  another's test repo is the coupling this whole split exists to remove.

  Every package's suite needs the repo, the pubsub and Atelier itself, and
  `mix test` at the umbrella root runs all four suites in **one** node — so the
  second one to start would fail on a tree the first already started. Each
  `test_helper.exs` calls this instead, and gets the tree whether or not it is
  the suite that created it.

  `extra` is what a package adds: the builder's suite adds an endpoint, because
  it is the package with screens to serve.
  """

  @spec start(list()) :: :ok
  def start(extra \\ []) do
    children =
      [Atelier.Config.repo!(), {Phoenix.PubSub, name: Atelier.Config.pubsub!()}, Atelier] ++ extra

    case Supervisor.start_link(children, strategy: :one_for_one, name: __MODULE__) do
      {:ok, _pid} ->
        :ok

      # Another package's suite got here first. Anything it did not start —
      # this package's endpoint, say — is started on its own.
      {:error, {:already_started, _pid}} ->
        Enum.each(extra, &start_one/1)
        :ok
    end
  end

  defp start_one(child) do
    case Supervisor.start_child(__MODULE__, child) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, :already_present} -> :ok
      other -> raise "could not start #{inspect(child)}: #{inspect(other)}"
    end
  end
end

defmodule Atelier.RunnerKeysTest do
  @moduledoc "Who the runner API lets in, and what a key is called once it has."

  use ExUnit.Case, async: false

  alias Atelier.RunnerKeys

  setup do
    previous = Application.get_env(:atelier, :runner_keys)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:atelier, :runner_keys, previous),
        else: Application.delete_env(:atelier, :runner_keys)
    end)
  end

  test "closed until a key is configured, and an unset variable is not a key" do
    Application.delete_env(:atelier, :runner_keys)
    refute RunnerKeys.serving?()

    Application.put_env(:atelier, :runner_keys, pool: nil, short: "too-short")
    refute RunnerKeys.serving?()
    assert RunnerKeys.authenticate("") == :error
    assert RunnerKeys.authenticate("too-short") == :error
  end

  test "a key is answered with its name; any configured key will do" do
    Application.put_env(:atelier, :runner_keys,
      build_pool: "build-pool-key-0123456789",
      build_pool_next: "build-pool-next-0123456789"
    )

    assert RunnerKeys.serving?()
    assert RunnerKeys.authenticate("build-pool-key-0123456789") == {:ok, "build_pool"}
    assert RunnerKeys.authenticate("build-pool-next-0123456789") == {:ok, "build_pool_next"}
    assert RunnerKeys.authenticate("build-pool-key-012345678") == :error
    assert RunnerKeys.authenticate(nil) == :error
  end
end

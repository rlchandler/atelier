defmodule Atelier.RunnerKeysTest do
  @moduledoc "Who the runner API lets in, and what a key is called once it has."

  use ExUnit.Case, async: false

  alias Atelier.RunnerKeys

  defmodule Tokens do
    @behaviour Atelier.RunnerKeys.Verifier

    @impl true
    def verify("run-7-token"), do: {:ok, "sprite:1/run:7"}
    def verify("build-pool-key-0123456789"), do: {:ok, "impostor"}
    def verify("nameless"), do: {:ok, ""}
    def verify(_token), do: :error
  end

  setup do
    previous =
      Map.new([:runner_keys, :runner_key_verifier], &{&1, Application.get_env(:atelier, &1)})

    on_exit(fn ->
      for {key, value} <- previous do
        if value,
          do: Application.put_env(:atelier, key, value),
          else: Application.delete_env(:atelier, key)
      end
    end)

    Application.delete_env(:atelier, :runner_key_verifier)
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

  test "a verifier opens the API on its own, and names what it issued" do
    Application.delete_env(:atelier, :runner_keys)
    Application.put_env(:atelier, :runner_key_verifier, Tokens)

    assert RunnerKeys.serving?()
    assert RunnerKeys.authenticate("run-7-token") == {:ok, "sprite:1/run:7"}
    assert RunnerKeys.authenticate("not-issued") == :error
    assert RunnerKeys.authenticate("") == :error
  end

  test "a configured key is matched before the verifier is asked" do
    Application.put_env(:atelier, :runner_keys, build_pool: "build-pool-key-0123456789")
    Application.put_env(:atelier, :runner_key_verifier, Tokens)

    assert RunnerKeys.authenticate("build-pool-key-0123456789") == {:ok, "build_pool"}
    assert RunnerKeys.authenticate("run-7-token") == {:ok, "sprite:1/run:7"}
  end

  test "a verifier that answers without a name has not let anyone in" do
    Application.put_env(:atelier, :runner_key_verifier, Tokens)

    assert RunnerKeys.authenticate("nameless") == :error
  end
end

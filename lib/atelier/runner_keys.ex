defmodule Atelier.RunnerKeys do
  @moduledoc """
  Who may call the runner API: a list of named keys.

      config :atelier,
        runner_keys: [
          build_pool: System.fetch_env!("ATELIER_RUNNER_KEY_BUILD"),
          # during a rotation, the next key alongside the current one
          build_pool_next: System.get_env("ATELIER_RUNNER_KEY_BUILD_NEXT")
        ]

  A runner presents one as a bearer token. The **name** of the key it matched
  is recorded on everything that request writes — a run, a claim, a test run,
  an uploaded file — so a record says where it was executed. Rotating a key is
  adding the new one, redeploying the runners with it, and removing the old.

  Separate from the transfer key on purpose: a transfer key lands drafts, a
  runner key writes runs and traces, and neither should imply the other.

  Fails closed. With no key configured, `serving?/0` is false and the runner
  API answers 404 to everything — an API nobody deliberately opened is not
  quietly open.

  Internal. The public API is `Atelier`.
  """

  @doc "Whether the runner API is served at all."
  @spec serving?() :: boolean()
  def serving?, do: keys() != []

  @doc """
  The name of the key `token` matches, or `:error`.

  Every configured key is compared, in constant time, whatever matched first —
  so how long the answer took does not say which key, or how much of one, was
  right.
  """
  @spec authenticate(term()) :: {:ok, String.t()} | :error
  def authenticate(token) when is_binary(token) and token != "" do
    keys()
    |> Enum.reduce(nil, fn {name, key}, found ->
      if Plug.Crypto.secure_compare(token, key) and is_nil(found), do: name, else: found
    end)
    |> case do
      nil -> :error
      name -> {:ok, name}
    end
  end

  def authenticate(_token), do: :error

  # Configured keys that are actually keys. An unset environment variable is a
  # nil, and a nil is not a key that matches the empty string.
  defp keys do
    :runner_keys
    |> Atelier.Config.env([])
    |> Enum.flat_map(fn
      {name, key} when is_binary(key) and byte_size(key) >= 16 -> [{to_string(name), key}]
      _ -> []
    end)
  end
end

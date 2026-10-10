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

  A host that issues its own short-lived credentials — one per sandboxed run —
  configures an `Atelier.RunnerKeys.Verifier` as well, and a token no key
  matches is passed to it.

  Fails closed. With no key and no verifier configured, `serving?/0` is false
  and the runner API answers 404 to everything — an API nobody deliberately
  opened is not quietly open.

  Internal. The public API is `Atelier`.
  """

  @doc "Whether the runner API is served at all."
  @spec serving?() :: boolean()
  def serving?, do: keys() != [] or verifier() != nil

  @doc """
  The name of the key `token` matches, or `:error`.

  Every configured key is compared, in constant time, whatever matched first —
  so how long the answer took does not say which key, or how much of one, was
  right. A token no key matches goes to the verifier, when there is one.
  """
  @spec authenticate(term()) :: {:ok, String.t()} | :error
  def authenticate(token) when is_binary(token) and token != "" do
    keys()
    |> Enum.reduce(nil, fn {name, key}, found ->
      if Plug.Crypto.secure_compare(token, key) and is_nil(found), do: name, else: found
    end)
    |> case do
      nil -> verify(token)
      name -> {:ok, name}
    end
  end

  def authenticate(_token), do: :error

  # A verifier that answers anything but a name has not said who this is.
  defp verify(token) do
    case verifier() do
      nil ->
        :error

      verifier ->
        case verifier.verify(token) do
          {:ok, name} when is_binary(name) and name != "" -> {:ok, name}
          _ -> :error
        end
    end
  end

  defp verifier, do: Atelier.Config.env(:runner_key_verifier)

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

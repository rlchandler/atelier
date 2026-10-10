defmodule Atelier.RunnerKeys.Verifier do
  @moduledoc """
  Runner credentials the host issues itself, in place of keys in config.

      config :atelier, runner_key_verifier: MyApp.RunTokens

  A key in `runner_keys:` lives as long as the config does. A host that starts
  a sandbox for one run — a Fly sprite running code an agent wrote — would
  rather hand it a token that expires with the run, and verifying that token is
  the host's business: it minted it, so it knows what one looks like.

  A token is checked against the configured `runner_keys:` first, and only a
  token none of them matches is passed to `c:verify/1`. The name it answers is
  recorded on everything the request writes, exactly as a key's name is, so
  make it say where the run executed — `"sprite:42/run:7"` — and keep it apart
  from the names in `runner_keys:`.

  Fails closed: answer `:error` for anything you did not issue, have revoked,
  or that has expired. With a verifier configured the runner API is served even
  when `runner_keys:` is empty.
  """

  @doc """
  The name a request made with `token` writes under, or `:error`.

  `token` is the bearer token of a runner API request or the key a runner
  socket connected with, never empty.
  """
  @callback verify(token :: String.t()) :: {:ok, name :: String.t()} | :error
end

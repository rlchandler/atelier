defmodule Atelier.Traces.Redactor do
  @moduledoc """
  Scrubs secrets out of captured payloads before they are persisted.

  In development these payloads are test prompts; in staging and production
  they are **customer data** — user messages, project contents, and whatever
  credentials got passed to a tool. Redaction defaults on.

  ## Mark, don't truncate

  Redacted values become `"__redacted__"` rather than being dropped or
  shortened. A shortened request is not replayable, and replay fidelity is
  the whole point of capturing `llm_interaction` — so the shape survives,
  only the value goes.

  ## What this cannot do

  It matches secrets by **key name**, so it cannot scrub PII from free-text
  user messages. Captured production conversations therefore inherit whatever
  retention and privacy obligations customer data carries.

  Internal. The public API is `Atelier`.
  """

  @placeholder "__redacted__"

  @secret_keys ~w(
    api_key apikey authorization auth_token access_token refresh_token bearer
    password passwd secret token private_key session_token
    aws_secret_access_key aws_access_key_id credentials
  )

  @doc "Recursively redact secret-keyed values in `term`. A no-op when the switch is off."
  @spec redact(term()) :: term()
  def redact(term) do
    if Atelier.Observability.redact?(), do: scrub(term), else: term
  end

  @doc "Redact unconditionally, ignoring the switch."
  @spec force(term()) :: term()
  def force(term), do: scrub(term)

  @doc "The marker left in place of a redacted value."
  def placeholder, do: @placeholder

  defp scrub(%DateTime{} = value), do: value
  defp scrub(%NaiveDateTime{} = value), do: value

  defp scrub(%{} = map) when not is_struct(map) do
    Map.new(map, fn {key, value} ->
      if secret_key?(key), do: {key, @placeholder}, else: {key, scrub(value)}
    end)
  end

  # Structs reaching here are already-serialized shapes; treat as opaque.
  defp scrub(%_{} = struct), do: struct
  defp scrub(list) when is_list(list), do: Enum.map(list, &scrub/1)
  defp scrub(other), do: other

  defp secret_key?(key) when is_atom(key), do: secret_key?(Atom.to_string(key))

  defp secret_key?(key) when is_binary(key) do
    normalized = key |> String.downcase() |> String.replace("-", "_")
    normalized in @secret_keys
  end

  defp secret_key?(_), do: false
end

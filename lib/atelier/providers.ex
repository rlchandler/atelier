defmodule Atelier.Providers do
  @moduledoc """
  The providers this node can reach, and the credentials for them.

      config :atelier,
        providers: [
          grok: [
            module: LangChain.ChatModels.ChatOpenAI,
            api_key: {:system, "GROK_API_KEY"},
            endpoint: "https://api.x.ai/v1/chat/completions"
          ],
          anthropic: [
            module: LangChain.ChatModels.ChatAnthropic,
            api_key: {:system, "ANTHROPIC_API_KEY"}
          ],
          ollama: [module: LangChain.ChatModels.ChatOllamaAI]
        ]

  A definition names a provider as a **string** — it is a row somebody edited in
  a browser, restored from a backup, or pushed from another environment. This
  table is what turns that string into something that can spend money, and the
  table lives in config, which a definition cannot reach. An unknown provider
  resolves to nothing rather than to an atom minted from a stored value.

  ## What each key is

    * `:module` — the chat-model module the runtime constructs. Held as a bare
      atom here so this module needs nothing loaded; the runtime that calls it
      is the one that knows what it is.
    * `:api_key` — a literal, `{:system, "VAR"}` read at runtime, a
      `{module, function, args}` call, or a zero-arity function. Omit it for a
      provider that needs none, which is how a local Ollama is expressed.

      The MFA form is there because a host usually already has somewhere its
      keys live, and two places holding the same secret is one place to forget.
    * anything else — passed to the module as-is. `:endpoint` is the common one.

  ## Read at runtime, never at compile time

  `{:system, "VAR"}` is resolved on each call. A release built without the
  variable and started with it works, which is the ordinary deployment shape and
  the reason not to bake the value in.
  """

  @doc "Every configured provider, by name."
  @spec all() :: keyword()
  def all, do: Application.get_env(:atelier, :providers, [])

  @doc """
  One provider's settings, or `nil`.

  Takes the string a definition carries. A name nothing configured is `nil`
  rather than an error: "this node cannot build that" is an answer the review
  screen and the runtime both want in words.
  """
  @spec config(String.t() | atom() | nil) :: keyword() | nil
  def config(nil), do: nil

  def config(provider) when is_atom(provider), do: Keyword.get(all(), provider)

  def config(provider) when is_binary(provider) do
    case safe_atom(provider) do
      nil -> nil
      atom -> config(atom)
    end
  end

  @doc """
  Whether this node could build a model for `provider`.

  Configured, and holding a credential if it needs one. This is what turns
  "staging runs on Anthropic and production does not" into a blocker on the
  review screen rather than a failure on the first real request.
  """
  @spec available?(String.t() | atom() | nil) :: boolean()
  def available?(provider) do
    case config(provider) do
      nil -> false
      settings -> not Keyword.has_key?(settings, :api_key) or api_key(settings) not in [nil, ""]
    end
  end

  @doc "The names a host has configured, for the model picker."
  @spec names() :: [atom()]
  def names, do: Keyword.keys(all())

  @doc """
  The resolved credential for a provider's settings, or `nil`.

  Separate from `config/1` so the secret is fetched at the moment it is needed
  and never sits in something that might be logged.
  """
  @spec api_key(keyword()) :: String.t() | nil
  def api_key(settings) do
    case Keyword.get(settings, :api_key) do
      nil -> nil
      {:system, var} -> System.get_env(var)
      {module, fun, args} when is_atom(module) and is_atom(fun) -> apply(module, fun, args)
      fun when is_function(fun, 0) -> fun.()
      value when is_binary(value) -> value
    end
  end

  # A provider name off a definition is a string from a database. `to_atom`
  # would mint one from anything anybody stored; `to_existing_atom` can only
  # name something this build already knows about, and an unknown one is the
  # finding rather than an exception.
  defp safe_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end
end

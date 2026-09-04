defmodule Atelier.LLM do
  @moduledoc """
  How this library asks its host to build a chat model.

  The library decides *which* model spec an agent version names. It never
  resolves provider configuration and it never holds a key — an edited,
  imported, or transferred definition must not be able to redirect spend or
  exfiltrate a credential, and the cleanest way to guarantee that is for the
  library to have no mechanism for it at all.

  So model construction is the host's job, behind this behaviour:

      config :atelier, llm: MyApp.AtelierLLM

      defmodule MyApp.AtelierLLM do
        @behaviour Atelier.LLM

        @impl true
        def build(agent, opts), do: MyApp.LLM.build(agent, opts)

        @impl true
        def fallback_models(agent, opts), do: MyApp.LLM.fallback_models(agent, opts)

        @impl true
        def available?(provider), do: MyApp.LLM.api_key(provider) != ""
      end

  `available?/1` is what lets the builder grey out a provider with no key
  configured on this node, and what makes "this definition names a model this
  environment cannot build" a validation failure at review time rather than a
  surprise in production.
  """

  @typedoc "The host's key for an agent profile, e.g. `:default` or `:infra_build`."
  @type agent :: atom()

  @doc "Build the primary chat model for an agent profile."
  @callback build(agent(), keyword()) :: struct()

  @doc "Build the ordered fallback chat models, dropping any the host cannot construct."
  @callback fallback_models(agent(), keyword()) :: [struct()]

  @doc "Whether this node can actually build a model for `provider`."
  @callback available?(provider :: atom()) :: boolean()

  @doc """
  Build a chat model from a definition's own model spec.

  `build/2` takes the host's *profile* — `:default`, `:infra_build` — which is
  what production asks for and what resolves that host's config merge. A
  definition names something more specific: `%{"provider" => "grok", "model" =>
  "grok-4.3", "temperature" => 0.2}`, which is the thing somebody edited in the
  builder and the thing a run has to honour.

  So this is the callback the runtime uses. It is separate from `build/2` rather
  than replacing it because they answer different questions, and a host that
  resolves a profile through three layers of config should not have to pretend a
  spec is a profile to serve one.
  """
  @callback chat_model(spec :: map(), opts :: keyword()) :: {:ok, struct()} | {:error, term()}
end

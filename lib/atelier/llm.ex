defmodule Atelier.LLM do
  @moduledoc """
  Build a chat model yourself, when the ordinary way will not do.

  **Most hosts do not implement this.** A definition names a provider and a
  model; `config :atelier, providers:` says how to reach one — see
  `Atelier.Providers` — and the runtime builds it from those two. That is the
  whole of it, and there is nothing to write.

  This is the override for a host whose construction genuinely is not a lookup:
  a credential fetched per request from a vault, a proxy that rewrites the model
  name, a provider whose client needs assembling rather than configuring.

      config :atelier, llm: MyApp.AtelierLLM

      defmodule MyApp.AtelierLLM do
        @behaviour Atelier.LLM

        @impl true
        def chat_model(spec, opts) do
          {:ok, MyApp.LLM.build(spec["provider"], spec["model"], opts)}
        end
      end

  Configured, it takes over completely: `config :atelier, providers:` is not
  consulted for construction, and every model in every mode comes from here.

  ## The narrower escape hatch, which is usually the right one

  A single call site that wants a particular model passes one:

      Atelier.build_agent(definition, chat_model: MyApp.LLM.build(:dashboard))

  That is checked before anything else and needs no behaviour at all. It is how
  a host shares one model between an agent and its middleware, and how a chain
  step is built with something the step's own code assembled.

  ## What it must return

  `{:ok, model}` where `model` is whatever the configured `Atelier.Runtime`
  accepts. For the shipped `Atelier.Runtime.Sagents` that means a LangChain
  chat model struct, because that is what `Sagents.Agent` takes and what
  `:replay` calls directly.

  That requirement belongs to the runtime rather than to this behaviour, which
  is why it is stated as a dependency rather than a type: a host on another
  framework returns whatever that framework wants.

  `{:error, reason}` for a model this node cannot build. An error, not a raise —
  "no key for this provider here" is an ordinary state of a laptop or a staging
  box, and it should reach the screen as a sentence.
  """

  @doc """
  Build a chat model from a definition's stored model spec.

  `spec` is the map off the definition — `%{"provider" => "grok", "model" =>
  "grok-4.3", "temperature" => 0.2}` — and it came out of a database, so it may
  have been edited in a browser, restored from a backup, or pushed from another
  environment. Treat every value in it as input.

  It may be empty. `opts` is the caller's `:model_opts`, and convention is that
  the caller wins over the definition.
  """
  @callback chat_model(spec :: map(), opts :: keyword()) :: {:ok, struct()} | {:error, term()}
end

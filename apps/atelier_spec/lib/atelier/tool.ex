defmodule Atelier.Tool do
  @moduledoc """
  What a tool implementation looks like.

  A tool has two halves. The **contract** — name, description, input schema —
  is data: the builder owns it, versions it, and shows it to the model. The
  **implementation** is this: an Elixir module the host writes and reviews as
  code. Nothing authored in a browser can ever run, and this behaviour is the
  line that guarantees it.

      defmodule MyApp.Tools.Weather do
        @behaviour Atelier.Tool

        @impl true
        def name, do: "weather"

        @impl true
        def inputs, do: ["city"]

        @impl true
        def output, do: %{"type" => "string", "description" => "A one-line forecast."}

        @impl true
        def run(%{"city" => city}, _context), do: {:ok, "Sunny in \#{city}."}
      end

      config :atelier, tools: [MyApp.Tools.Weather]

  That list is the registry. Listing a module is what makes its tool exist:
  the publish gate refuses a definition naming a tool that is not listed, the
  catalog links each contract to its module, and the runtime binds the two when
  it builds an agent.

  ## `inputs/0` and `output/0` are required

  Not decoration. They are how the library checks that the code does what the
  contract says — an argument the contract requires that nothing reads, an
  argument the code reads that the contract never sends, an output shape that
  disagrees. The compiler makes a module say what it fulfils; the fulfilment
  check compares that to the contract; a tool experiment runs the real thing.
  Together they are as close to a guarantee as anything outside a type system.

  `inputs/0` names the arguments the code actually reads. `output/0` is the
  shape of the first element `run/2` returns — what the model receives — as a
  JSON-schema-like map.

  ## `run/2`

  `args` is the map the model sent, with string keys, already checked for the
  contract's required arguments. `context` is whatever the call site passed as
  `:tool_context` when it built the agent — a conversation id, a working
  directory. Answer `{:ok, result}` to show the model `result`;
  `{:ok, result, processed}` to also hand the application `processed`;
  `{:error, message}` to tell the model it failed.

  ## `build/1`, when the function itself needs shaping

  Optional, and **the one part of this behaviour that is not portable.** A tool
  that must hand-craft the runtime's own callable type — to set a custom
  display string, or to run asynchronously, or anything else only that
  framework offers — exports `build/1` and receives the contract as a map with
  `"name"`, `"description"` and `"input_schema"`. It returns whatever the
  configured adapter expects: under the shipped Sagents adapter, a
  `LangChain.Function`.

  Because the return type is the adapter's, a tool that exports `build/1` runs
  only on adapters that understand it. A tool that implements `run/2` and
  nothing else runs everywhere. Reach for `build/1` when you need the escape
  hatch and accept what it costs.

  When it is present the adapter uses it and does not call `run/2`, though
  `run/2` is still what a tool experiment invokes, so keep it honest.
  """

  @doc "The tool's name. Must equal the contract's."
  @callback name() :: String.t()

  @doc "The tool body. The first element of the result is what the model sees."
  @callback run(args :: map(), context :: map()) ::
              {:ok, term()} | {:ok, term(), term()} | {:error, String.t()}

  @doc "The argument names this implementation reads."
  @callback inputs() :: [String.t()]

  @doc "The shape of what `run/2` shows the model."
  @callback output() :: map()

  @doc """
  Optional: the adapter's own callable type, instead of one wrapped around
  `run/2`. Not portable between adapters — see the moduledoc.
  """
  @callback build(contract :: map()) :: struct()

  @optional_callbacks build: 1
end

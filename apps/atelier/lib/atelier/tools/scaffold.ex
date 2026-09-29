defmodule Atelier.Tools.Scaffold do
  @moduledoc """
  Generates the Elixir a contract is waiting for.

  Contract-first authoring leaves a gap: somebody wrote what the tool promises,
  and now somebody has to write the code that keeps the promise. Handing them a
  correct stub — right module name, right callbacks, the schema's arguments
  already destructured in a comment — is the difference between a five-minute
  task and a fifteen-minute one spent rereading a behaviour.

  It generates **text**, never a file and never a running module. The library
  cannot write to the host's source tree and must not try: the point of the
  contract/implementation split is that behaviour arrives through code review.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Schema.ToolContract

  @doc """
  The implementation stub for a contract, as source text.

  `:module` names the module to generate; it defaults to something reasonable
  derived from the tool name, which the host will almost certainly want to
  change to match its own namespace.
  """
  @spec implementation(ToolContract.t(), keyword()) :: String.t()
  def implementation(%ToolContract{} = contract, opts \\ []) do
    module = Keyword.get(opts, :module, default_module(contract.name))
    behaviour = Keyword.get(opts, :behaviour, "Atelier.Tool")

    """
    defmodule #{module} do
      @moduledoc \"\"\"
      #{contract.description || "TODO: describe what this tool does."}

      Implements the `#{contract.name}` contract.
      \"\"\"

      @behaviour #{behaviour}

      @impl true
      def name, do: "#{contract.name}"

      @impl true
      def inputs, do: #{inspect(argument_names(contract))}

      @impl true
      def output, do: %{"type" => "string", "description" => "TODO: what this returns."}

      @impl true
      def run(args, _context) do
    #{argument_comment(contract)}
        _ = args

        {:error, "#{contract.name} is not implemented yet"}
      end
    end
    """
  end

  @doc """
  The config line that registers the module.

  Registration is a separate step from writing the module, and forgetting it
  produces a module that exists and a tool that does not — which is confusing
  in exactly the way a generated reminder prevents.
  """
  @spec registration(ToolContract.t(), keyword()) :: String.t()
  def registration(%ToolContract{} = contract, opts \\ []) do
    module = Keyword.get(opts, :module, default_module(contract.name))
    "config :atelier, tools: [#{module}]  # add to the list"
  end

  defp argument_names(%ToolContract{input_schema: %{"properties" => props}}) when is_map(props),
    do: props |> Map.keys() |> Enum.sort()

  defp argument_names(_contract), do: []

  @doc "A suggested module name for a tool, in the host's namespace."
  @spec default_module(String.t()) :: String.t()
  def default_module(name) do
    "MyApp.Tools." <> Macro.camelize(name)
  end

  # The schema's own field list, as a comment. Not destructured into the
  # function head: a stub that pattern-matches on keys the caller may not send
  # fails at the match rather than at the validation, which is a worse first
  # experience of a new tool.
  defp argument_comment(%ToolContract{input_schema: %{"properties" => props}})
       when is_map(props) and map_size(props) > 0 do
    lines =
      props
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join("\n", fn {key, spec} ->
        type = (is_map(spec) && spec["type"]) || "any"
        "    #   #{key} (#{type})"
      end)

    "    # Arguments from the contract:\n" <> lines <> "\n"
  end

  defp argument_comment(_contract), do: "    # This contract declares no arguments.\n"
end

defmodule Atelier.Tools.Spec do
  @moduledoc """
  A tool offered to a model, described without naming a framework.

  Every framework has its own type for "a function the model may call", and
  they differ in name, in shape and in what a call is handed. A caller that
  wants to offer a tool — the assistant offering a surface's actions, a host
  passing `tools:` to a run — should not have to know which one is installed,
  so it passes these and the adapter converts them.

  This is the counterpart of `Atelier.Tool` for tools that are not in the
  catalog. A catalog tool is a contract plus a module, resolved at build time
  from what a definition names. A spec is a tool assembled right there in the
  caller, with a closure rather than a module behind it, and no versioning or
  review because it is not a thing a person authors.

      %Atelier.Tools.Spec{
        name: "open_draft",
        description: "Open a draft on this agent.",
        schema: %{"type" => "object", "properties" => %{}},
        run: fn _args, _context -> {:ok, "opened"} end
      }

  `run` is given the model's arguments as a string-keyed map and whatever
  context the adapter threads through, and answers `{:ok, result}` or
  `{:error, reason}`. An adapter converts one of these into its own function
  type in whatever way that framework requires.

  Internal. The public API is `Atelier`.
  """

  @enforce_keys [:name, :run]
  defstruct [:name, :run, description: "", schema: %{"type" => "object", "properties" => %{}}]

  @type t :: %__MODULE__{
          name: String.t(),
          description: String.t(),
          schema: map(),
          run: (map(), term() -> {:ok, term()} | {:error, term()})
        }

  @doc "Whether `term` is a tool spec."
  @spec spec?(term()) :: boolean()
  def spec?(%__MODULE__{}), do: true
  def spec?(_), do: false
end

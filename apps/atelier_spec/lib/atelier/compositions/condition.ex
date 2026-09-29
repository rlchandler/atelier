defmodule Atelier.Compositions.Condition do
  @moduledoc """
  Whether an edge is taken, given what the run has written so far.

  An edge may carry a `"when"`. Nothing evaluated it until routing needed it, and
  an edge that is always taken is the only shape a chain, a graph or a fan-out
  has — so this is the one piece of the topology that exists for one family of
  patterns and is read by the engine for all of them.

  ## The vocabulary, and why it is closed

  Five forms, and no expression language:

      nil                                         always
      %{"key" => "route", "equals" => "refund"}   the value at that key
      %{"key" => "route", "in" => ["a", "b"]}     any of these
      %{"key" => "route", "matches" => "^ref"}    a regular expression
      %{"key" => "notes", "present" => true}      written, and not empty
      %{"otherwise" => true}                      no sibling edge was taken

  A condition is stored, versioned, reviewed and run by a worker nobody is
  watching. An expression language would make the reviewer's question — "what
  does this route on?" — unanswerable without executing it, and would make a
  composition a program the library evaluates rather than data it reads. Five
  forms cover routing; a sixth is a deliberate edit with a reviewer attached.

  ## Matching is forgiving, because the value comes from a model

  `equals` and `in` compare trimmed and case-insensitively. A router branches on
  something an agent wrote, and a branch that misses because the model answered
  `"Refund"` where the edge says `"refund"` is a bug nobody can see from the
  composition. `matches` is case-insensitive for the same reason.

  ## `otherwise` is the default branch

  It is taken only when no other edge out of the same node was, which is what a
  reviewer means by "and if none of those". Evaluated after the rest, so the
  order edges are written in does not decide it.

  Internal. The public API is `Atelier`.
  """

  @doc "Every form a condition may take, for a validator and an editor."
  @spec forms() :: [String.t()]
  def forms, do: ~w(always equals in matches present otherwise)

  @doc """
  Whether `condition` is one this build can evaluate.

  Checked when a version is created, because a condition nobody can evaluate is
  a branch that silently never runs.
  """
  @spec valid?(term()) :: boolean()
  def valid?(nil), do: true
  def valid?(%{"otherwise" => true}), do: true

  def valid?(%{"key" => key} = condition) when is_binary(key) do
    cond do
      is_binary(condition["equals"]) -> true
      is_list(condition["in"]) and condition["in"] != [] -> true
      is_binary(condition["matches"]) -> regex?(condition["matches"])
      is_boolean(condition["present"]) -> true
      true -> false
    end
  end

  def valid?(_condition), do: false

  @doc "The form `condition` takes, as a word a person reads."
  @spec form(term()) :: String.t()
  def form(nil), do: "always"
  def form(%{"otherwise" => true}), do: "otherwise"

  def form(%{} = condition) do
    Enum.find(~w(equals in matches present), "always", &Map.has_key?(condition, &1))
  end

  def form(_condition), do: "always"

  @doc """
  Whether `condition` holds, given the run's shared state.

  `otherwise` is answered by `taken/3`, which knows about an edge's siblings;
  asked here it is false, because on its own it means nothing.
  """
  @spec holds?(term(), map()) :: boolean()
  def holds?(nil, _state), do: true
  def holds?(%{"otherwise" => true}, _state), do: false

  def holds?(%{"key" => key} = condition, state) when is_binary(key) do
    value = Map.get(state || %{}, key)

    cond do
      is_binary(condition["equals"]) -> same?(value, condition["equals"])
      is_list(condition["in"]) -> Enum.any?(condition["in"], &same?(value, &1))
      is_binary(condition["matches"]) -> matches?(value, condition["matches"])
      is_boolean(condition["present"]) -> present?(value) == condition["present"]
      true -> false
    end
  end

  def holds?(_condition, _state), do: false

  @doc """
  Which of `edges` out of one node are taken, given the state.

  All of them, for a plain graph where nothing carries a condition. For a router,
  the ones whose condition holds — and if none does, the `otherwise` edges. A
  node with several matching branches takes all of them, which is a fan-out with
  a condition on it and a legitimate thing to write.
  """
  @spec taken([map()], map()) :: [map()]
  def taken(edges, state) do
    {defaults, conditional} = Enum.split_with(edges, &default?/1)

    case Enum.filter(conditional, &holds?(&1["when"], state)) do
      [] -> defaults
      matched -> matched
    end
  end

  defp default?(edge), do: match?(%{"otherwise" => true}, edge["when"])

  defp same?(value, expected), do: normalise(value) == normalise(expected)

  defp matches?(value, pattern) do
    case Regex.compile(pattern, "i") do
      {:ok, regex} -> Regex.match?(regex, to_text(value))
      {:error, _reason} -> false
    end
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?([]), do: false
  defp present?(map) when map == %{}, do: false
  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: true

  defp normalise(value), do: value |> to_text() |> String.trim() |> String.downcase()

  defp to_text(nil), do: ""
  defp to_text(value) when is_binary(value), do: value
  defp to_text(value), do: inspect(value)

  defp regex?(pattern), do: match?({:ok, _regex}, Regex.compile(pattern))
end

defmodule Atelier.TextDiff do
  @moduledoc """
  Line-level difference between two pieces of text.

  Definitions get a structural diff, because their shape is known. Responses do
  not have a shape — they are prose the model wrote — so comparing two of them
  means comparing lines.

  This is a plain longest-common-subsequence diff. The inputs are model
  responses: tens of lines, occasionally hundreds. An O(n·m) table is entirely
  adequate at that size, and the alternative is importing a diff library to save
  microseconds nobody will notice on text a human is about to read anyway.

  Very large inputs fall back to a whole-block replacement rather than building a
  table big enough to hurt — a diff of two thousand-line responses would be
  unreadable regardless.

  Internal. The public API is `Atelier`.
  """

  @max_lines 400

  @typedoc "`:eq` unchanged, `:del` only in the first, `:ins` only in the second."
  @type op :: {:eq | :del | :ins, String.t()}

  @doc """
  Compare two strings line by line.

      iex> Atelier.TextDiff.lines("a\\nb", "a\\nc")
      [{:eq, "a"}, {:del, "b"}, {:ins, "c"}]
  """
  @spec lines(String.t() | nil, String.t() | nil) :: [op()]
  def lines(before_text, after_text) do
    a = split(before_text)
    b = split(after_text)

    cond do
      a == b -> Enum.map(a, &{:eq, &1})
      length(a) > @max_lines or length(b) > @max_lines -> replacement(a, b)
      true -> walk(a, b, lcs_table(a, b), 0, 0, [])
    end
  end

  @doc "Whether two texts differ at all."
  @spec changed?(String.t() | nil, String.t() | nil) :: boolean()
  def changed?(before_text, after_text), do: split(before_text) != split(after_text)

  @doc "Counts of added and removed lines, for a summary line."
  @spec summary([op()]) :: %{added: non_neg_integer(), removed: non_neg_integer()}
  def summary(ops) do
    %{
      added: Enum.count(ops, &match?({:ins, _}, &1)),
      removed: Enum.count(ops, &match?({:del, _}, &1))
    }
  end

  defp split(nil), do: []
  defp split(""), do: []
  defp split(text) when is_binary(text), do: String.split(text, "\n")

  defp replacement(a, b), do: Enum.map(a, &{:del, &1}) ++ Enum.map(b, &{:ins, &1})

  # table[i][j] = length of the LCS of a[i..] and b[j..]
  defp lcs_table(a, b) do
    a_arr = List.to_tuple(a)
    b_arr = List.to_tuple(b)
    n = tuple_size(a_arr)
    m = tuple_size(b_arr)

    for i <- n..0//-1, j <- m..0//-1, reduce: %{} do
      table ->
        value =
          cond do
            i == n or j == m -> 0
            elem(a_arr, i) == elem(b_arr, j) -> Map.fetch!(table, {i + 1, j + 1}) + 1
            true -> max(Map.fetch!(table, {i + 1, j}), Map.fetch!(table, {i, j + 1}))
          end

        Map.put(table, {i, j}, value)
    end
  end

  defp walk(a, b, table, i, j, acc) do
    a_arr = List.to_tuple(a)
    b_arr = List.to_tuple(b)
    do_walk(a_arr, b_arr, table, i, j, acc) |> Enum.reverse()
  end

  defp do_walk(a, b, table, i, j, acc) do
    n = tuple_size(a)
    m = tuple_size(b)

    cond do
      i >= n and j >= m ->
        acc

      i < n and j < m and elem(a, i) == elem(b, j) ->
        do_walk(a, b, table, i + 1, j + 1, [{:eq, elem(a, i)} | acc])

      # Ties go to the deletion, so a changed line reads as "was X, now Y"
      # rather than "now Y, was X" — which is the order every diff a reader has
      # seen before uses.
      i < n and (j >= m or Map.fetch!(table, {i + 1, j}) >= Map.fetch!(table, {i, j + 1})) ->
        do_walk(a, b, table, i + 1, j, [{:del, elem(a, i)} | acc])

      true ->
        do_walk(a, b, table, i, j + 1, [{:ins, elem(b, j)} | acc])
    end
  end
end

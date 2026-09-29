defmodule Atelier.Web.Testing.CaseForm do
  @moduledoc """
  The test case form's state, and the translation between it and a case.

  A case is a fixture plus what has to be true about the answer. The form
  offers that second half as **expected output** — *contains*, *equals*,
  *matches*, *judged by* — and stores it as the assertions the library already
  evaluates. The full tier/kind/config builder sits behind an "advanced"
  disclosure for the assertions that have no short name.

  Pure functions over a string-keyed map, so the translation is testable
  without a LiveView.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Schema.TestCase

  @type form :: %{String.t() => term()}

  # What the friendly rows can say, per subject. Each maps to exactly one
  # assertion, so a row is an assertion somebody could have written by hand.
  @agent_expectations [
    {"contains", "contains", "textual", "contains", "text"},
    {"not_contains", "does not contain", "textual", "not_contains", "text"},
    {"equals", "equals", "textual", "equals", "text"},
    {"matches", "matches (regex)", "textual", "matches", "pattern"},
    {"judge", "judged by a rubric", "semantic", "judge", "rubric"}
  ]

  # A composition's answer is half of what it did; the route it took is the
  # other half, and for a router it is the more important half. These are the
  # path claims a person can make without opening the advanced builder.
  @composition_expectations [
    {"node_completed", "this node ran", "structural", "node_completed", "name"},
    {"node_not_run", "this node did not run", "structural", "node_not_run", "name"},
    {"path_was", "the path was (nodes, comma separated)", "structural", "path_was", "nodes"}
  ]

  @tool_expectations [
    {"accepts", "the contract accepts the arguments", "tool_schema", "accepts", nil},
    {"rejects", "the contract rejects the arguments", "tool_schema", "rejects", nil},
    {"ok", "it runs without error", "tool_result", "ok", nil},
    {"error", "it runs and reports an error", "tool_result", "error", nil},
    {"result_contains", "the result contains", "tool_result", "contains", "text"},
    {"result_matches", "the result matches (regex)", "tool_result", "matches", "pattern"}
  ]

  @doc "The expectation rows a subject kind offers: `{value, label, needs_text?}`."
  @spec expectations(:agent | :tool | :composition) :: [{String.t(), String.t(), boolean()}]
  def expectations(:tool),
    do: Enum.map(@tool_expectations, &{elem(&1, 0), elem(&1, 1), elem(&1, 4) != nil})

  def expectations(:composition),
    do:
      Enum.map(
        @composition_expectations ++ @agent_expectations,
        &{elem(&1, 0), elem(&1, 1), elem(&1, 4) != nil}
      )

  def expectations(_kind),
    do: Enum.map(@agent_expectations, &{elem(&1, 0), elem(&1, 1), elem(&1, 4) != nil})

  @doc "The classes a case of this kind may be."
  @spec classes(:agent | :tool | :composition) :: [{String.t(), String.t()}]
  def classes(:tool),
    do: [{"schema", "Check the contract only"}, {"invoke", "Run the implementation"}]

  def classes(_kind),
    do: [
      {"replay", "Replay — one call, no agent"},
      {"stubbed", "Run the agent, tools stubbed"},
      {"integration", "Run the agent, tools for real"}
    ]

  @doc "An empty form for a new case."
  @spec blank(:agent | :tool | :composition) :: form()
  def blank(kind) do
    %{
      "name" => "",
      "description" => "",
      "fixture_id" => "",
      "test_class" => if(kind == :tool, do: "schema", else: "stubbed"),
      "expectations" => [%{"kind" => default_kind(kind), "value" => ""}],
      "advanced" => "",
      "stubs" => %{},
      "samples" => "1",
      "pass_threshold" => "1",
      "required" => false
    }
  end

  defp default_kind(:tool), do: "accepts"
  defp default_kind(_), do: "contains"

  @doc "The form for an existing case."
  @spec from_case(TestCase.t()) :: form()
  def from_case(%TestCase{} = test_case) do
    kind = if TestCase.tool?(test_case), do: :tool, else: :agent
    {rows, leftovers} = split_assertions(test_case.assertions || [], kind)

    %{
      "name" => test_case.name || "",
      "description" => test_case.description || "",
      "fixture_id" => test_case.fixture_id || "",
      "test_class" => test_case.test_class || "stubbed",
      "expectations" =>
        if(rows == [], do: [%{"kind" => default_kind(kind), "value" => ""}], else: rows),
      "advanced" => if(leftovers == [], do: "", else: Jason.encode!(leftovers, pretty: true)),
      "stubs" => Atelier.Web.Testing.Stubs.to_boxes(test_case.tool_stubs),
      "samples" => to_string(test_case.samples || 1),
      "pass_threshold" => to_string(test_case.pass_threshold || 1),
      "required" => test_case.required || false
    }
  end

  @doc "A form pre-filled from a run: the fixture it used and the class it ran in."
  @spec from_run(:agent | :tool | :composition, map()) :: form()
  def from_run(kind, run) do
    kind
    |> blank()
    |> Map.merge(%{
      "name" => "case from run #{run.seq}",
      "fixture_id" => run.fixture_id || "",
      "test_class" => run.mode || "stubbed"
    })
  end

  @doc """
  Put assertions on the form: the ones the friendly rows can say become
  rows, the rest go to the advanced editor. What the assistant's edits use.
  """
  @spec put_assertions(form(), [map()], :agent | :tool | :composition) :: form()
  def put_assertions(form, assertions, kind) do
    {rows, leftovers} = split_assertions(assertions, kind)

    form
    |> Map.put(
      "expectations",
      if(rows == [], do: [%{"kind" => default_kind(kind), "value" => ""}], else: rows)
    )
    |> Map.put(
      "advanced",
      if(leftovers == [], do: "", else: Jason.encode!(leftovers, pretty: true))
    )
  end

  @doc "Fold a `phx-change` into the form."
  @spec apply_params(form(), map()) :: form()
  def apply_params(form, params) do
    form
    |> put_string(params, "name")
    |> put_string(params, "description")
    |> put_string(params, "fixture_id")
    |> put_string(params, "test_class")
    |> put_string(params, "advanced")
    |> put_string(params, "samples")
    |> put_string(params, "pass_threshold")
    |> Map.put("required", params["required"] in ["true", "on", true])
    |> Map.put("expectations", expectations_from(params, form["expectations"]))
    |> Map.put("stubs", Map.merge(form["stubs"] || %{}, params["stubs"] || %{}))
  end

  defp put_string(form, params, key) do
    case Map.fetch(params, key) do
      {:ok, value} when is_binary(value) -> Map.put(form, key, value)
      _ -> form
    end
  end

  # Rows arrive as %{"0" => %{...}}; the index order is what the author sees.
  defp expectations_from(%{"expectations" => rows}, _current) when is_map(rows) do
    rows
    |> Enum.sort_by(fn {index, _} -> String.to_integer(index) end)
    |> Enum.map(fn {_, row} ->
      %{"kind" => row["kind"] || "contains", "value" => row["value"] || ""}
    end)
  end

  defp expectations_from(_params, current), do: current || []

  @doc "One more expectation row."
  @spec add_expectation(form(), :agent | :tool | :composition) :: form()
  def add_expectation(form, kind) do
    Map.update(
      form,
      "expectations",
      [],
      &(&1 ++ [%{"kind" => default_kind(kind), "value" => ""}])
    )
  end

  @doc "Drop the row at `index`, keeping at least one."
  @spec remove_expectation(form(), integer()) :: form()
  def remove_expectation(form, index) do
    rows = List.delete_at(form["expectations"] || [], index)

    Map.put(
      form,
      "expectations",
      if(rows == [], do: [%{"kind" => "contains", "value" => ""}], else: rows)
    )
  end

  @doc """
  The attributes to save.

  Blank expectation rows are dropped rather than saved as assertions that can
  never pass. The advanced JSON, when present, must be a list of assertions;
  anything else is an error the form shows rather than a silent drop.
  """
  @spec to_attrs(form(), :agent | :tool | :composition) :: {:ok, map()} | {:error, String.t()}
  def to_attrs(form, kind) do
    with {:ok, advanced} <- decode_advanced(form["advanced"]),
         {:ok, stubs} <- decode_stubs(form["stubs"] || %{}) do
      rows =
        (form["expectations"] || [])
        |> Enum.map(&row_to_assertion(&1, kind))
        |> Enum.reject(&is_nil/1)

      {:ok,
       %{
         "name" => String.trim(form["name"] || ""),
         "description" => blank_to_nil(form["description"]),
         "fixture_id" => blank_to_nil(form["fixture_id"]),
         "test_class" => form["test_class"] || "stubbed",
         "assertions" => rows ++ advanced,
         "tool_stubs" => stubs,
         "samples" => to_integer(form["samples"], 1),
         "pass_threshold" => to_integer(form["pass_threshold"], 1),
         "required" => form["required"] == true
       }}
    end
  end

  defp row_to_assertion(%{"kind" => kind, "value" => value}, subject_kind) do
    case List.keyfind(table_for(subject_kind), kind, 0) do
      nil ->
        nil

      {_, _, tier, assertion_kind, nil} ->
        %{"tier" => tier, "kind" => assertion_kind, "config" => %{}}

      {_, _, tier, assertion_kind, config_key} ->
        if String.trim(value || "") == "",
          do: nil,
          else: %{
            "tier" => tier,
            "kind" => assertion_kind,
            "config" => %{config_key => config_value(config_key, value)}
          }
    end
  end

  defp table_for(:tool), do: @tool_expectations
  defp table_for(:composition), do: @composition_expectations ++ @agent_expectations
  defp table_for(_kind), do: @agent_expectations

  # `path_was` takes a list, and a form field is a string. One comma-separated
  # box beats three of them, and it is the only place the two disagree.
  defp config_value("nodes", value),
    do: value |> to_string() |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp config_value(_key, value), do: value

  defp row_value("nodes", value) when is_list(value), do: Enum.join(value, ", ")
  defp row_value(_key, value), do: value

  # An assertion the friendly rows can express comes back as a row; the rest
  # go to the advanced editor, so nothing a case already asserts is lost by
  # opening it in the form.
  defp split_assertions(assertions, kind) do
    table = table_for(kind)

    Enum.reduce(assertions, {[], []}, fn assertion, {rows, rest} ->
      match =
        Enum.find(table, fn {_, _, tier, akind, config_key} ->
          assertion["tier"] == tier and assertion["kind"] == akind and
            (is_nil(config_key) or
               Map.keys(assertion["config"] || %{}) == [config_key])
        end)

      case match do
        {value, _, _, _, nil} ->
          {rows ++ [%{"kind" => value, "value" => ""}], rest}

        {value, _, _, _, key} ->
          {rows ++ [%{"kind" => value, "value" => row_value(key, assertion["config"][key])}],
           rest}

        nil ->
          {rows, rest ++ [assertion]}
      end
    end)
  end

  defp decode_advanced(nil), do: {:ok, []}

  defp decode_advanced(raw) do
    case String.trim(raw) do
      "" ->
        {:ok, []}

      text ->
        case Jason.decode(text) do
          {:ok, list} when is_list(list) -> {:ok, list}
          {:ok, _} -> {:error, "advanced assertions must be a JSON list"}
          {:error, _} -> {:error, "advanced assertions are not valid JSON"}
        end
    end
  end

  # Text that parses as JSON is that value; anything else is the string the
  # tool is said to have returned. A blank box is a tool this case does not stub.
  defp decode_stubs(stubs), do: {:ok, Atelier.Web.Testing.Stubs.decode(stubs)}

  defp to_integer(raw, default) do
    case Integer.parse(to_string(raw || "")) do
      {n, _} -> n
      :error -> default
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)
end

defmodule Atelier.Assistant.Surfaces.Case do
  @moduledoc """
  The test cases screens: the list, and the form for a new or an edited case.

  Assertions are validated through the library's own validator before they
  land on the form, so the model cannot write one the runner would refuse.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Assistant.Surface

  alias Atelier.Assistant.Context
  alias Atelier.Assistant.Surface
  alias Atelier.Web.Testing.CaseForm
  alias Atelier.Web.Testing.Messages

  @impl true
  def name, do: "the test cases screen"

  @impl true
  def context(assigns) do
    kind = assigns[:kind] || :agent
    form = assigns[:case_form]

    Context.block("The agent", Context.definition(assigns[:definition])) <>
      Context.block(
        "Fixtures (name — first message)",
        Enum.map(assigns[:fixtures] || [], &fixture_summary/1)
      ) <>
      Context.block(
        "Existing cases (name · class · last result)",
        Enum.map(assigns[:cases] || [], &case_summary(&1, assigns[:latest] || %{}))
      ) <>
      Context.block(
        "Assertion kinds the form offers",
        Enum.map(CaseForm.expectations(kind), fn {value, label, text?} ->
          "#{value} — #{label}#{if text?, do: " (takes a value)"}"
        end)
      ) <>
      Context.block("Assertion shape for set_assertions", assertion_shape(kind)) <>
      Context.block(
        "Tools the agent may call (for stubs)",
        Enum.map((assigns[:definition] && assigns[:definition].tools) || [], & &1)
      ) <>
      Context.block("The case form as it stands", form && form_text(form, assigns))
  end

  defp fixture_summary(fixture) do
    first = fixture.input["messages"] |> List.wrap() |> List.first()

    "#{fixture.name} — #{if first, do: String.slice(Messages.text_of(first["content"]), 0, 80), else: "(no messages)"}"
  end

  defp case_summary(test_case, latest) do
    result = Map.get(latest, test_case.id)
    "#{test_case.name} · #{test_case.test_class} · #{(result && result.outcome) || "not run"}"
  end

  defp assertion_shape(:tool) do
    ~s({"tier": "tool_schema"|"tool_result", "kind": "accepts"|"rejects"|"ok"|"error"|"contains"|"matches", "config": {"text": "..."} or {"pattern": "..."} or {}})
  end

  defp assertion_shape(_) do
    ~s({"tier": "textual", "kind": "contains"|"not_contains"|"equals"|"matches", "config": {"text": "..."}} or {"pattern": "..."}; {"tier": "semantic", "kind": "judge", "config": {"rubric": "..."}}; {"tier": "structural", "kind": "no_error"|"tool_called", "config": {}} or {"name": "tool"})
  end

  defp form_text(form, assigns) do
    fixture = Enum.find(assigns[:fixtures] || [], &(&1.id == form["fixture_id"]))

    "name: #{form["name"]}\nfixture: #{(fixture && fixture.name) || "(none picked)"}\nclass: #{form["test_class"]}\n" <>
      "expectations: #{Context.json(form["expectations"])}\nadvanced: #{form["advanced"]}\nstubs: #{Context.json(form["stubs"])}"
  end

  @assertions_schema %{
    "type" => "object",
    "properties" => %{"assertions" => %{"type" => "array", "items" => %{"type" => "object"}}},
    "required" => ["assertions"]
  }

  @impl true
  def tools(assigns) do
    editing? = assigns[:live_action] in [:new_case, :edit_case]

    form_tools = [
      Surface.tool(
        "set_assertions",
        "Replace the form's assertions with `assertions` (see the assertion shape). Each is validated first.",
        @assertions_schema,
        :apply,
        fn args, _ -> {:apply, {:set_assertions, List.wrap(args["assertions"])}} end
      ),
      Surface.tool(
        "set_stubs",
        "Set what each tool returns in a stubbed run: `stubs`, an object of tool name to reply (text, or JSON for a structured reply).",
        %{
          "type" => "object",
          "properties" => %{"stubs" => %{"type" => "object"}},
          "required" => ["stubs"]
        },
        :apply,
        fn args, _ -> {:apply, {:set_stubs, args["stubs"] || %{}}} end
      ),
      Surface.tool(
        "pick_fixture",
        "Pick the fixture the case runs against, by `name`.",
        ["name"],
        :apply,
        fn args, _ -> {:apply, {:pick_fixture, args["name"]}} end
      ),
      Surface.tool(
        "set_case_name",
        "Set the form's `name`, `description`, and `test_class` (replay, stubbed, or integration).",
        ["name", "description", "test_class"],
        :apply,
        fn args, _ -> {:apply, {:set_case_name, args}} end
      )
    ]

    list_tools = [
      Surface.tool(
        "create_test_case",
        "Create a case outright: `name`, `fixture` (a fixture's name), `test_class`, and `assertions` (see the shape). Use this from the list.",
        %{
          "type" => "object",
          "properties" => %{
            "name" => %{"type" => "string"},
            "fixture" => %{"type" => "string"},
            "test_class" => %{"type" => "string"},
            "assertions" => %{"type" => "array", "items" => %{"type" => "object"}}
          },
          "required" => ["name", "fixture", "assertions"]
        },
        :write,
        fn args, env -> create(args, env) end
      ),
      Surface.tool(
        "explain_result",
        "The last result of a case, by `name`: what each assertion saw.",
        ["name"],
        :read,
        fn args, env -> explain(args["name"], env) end
      )
    ]

    if editing?, do: form_tools ++ list_tools, else: list_tools
  end

  @doc false
  def validate(assertions) do
    Enum.reduce_while(assertions, {:ok, []}, fn assertion, {:ok, acc} ->
      assertion = Map.new(assertion, fn {k, v} -> {to_string(k), v} end)

      case Atelier.Tests.Assertion.validate(assertion) do
        :ok -> {:cont, {:ok, acc ++ [assertion]}}
        {:error, why} -> {:halt, {:error, "#{Context.json(assertion)}: #{inspect(why)}"}}
      end
    end)
  end

  defp create(args, env) do
    fixture = Enum.find(env.assigns[:fixtures] || [], &(&1.name == args["fixture"]))

    with %{} <- fixture || {:error, "no fixture named #{inspect(args["fixture"])}"},
         {:ok, assertions} <- validate(List.wrap(args["assertions"])),
         {:ok, test_case} <-
           Atelier.Tests.create(env.assigns[:subject], %{
             "name" => args["name"],
             "description" => args["description"],
             "fixture_id" => fixture.id,
             "test_class" => args["test_class"] || "stubbed",
             "assertions" => assertions,
             "origin" => "ui"
           }) do
      {:ok, "created the case #{test_case.name} with #{length(assertions)} assertions",
       reload: true}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Atelier.Web.Testing.FixtureForm.errors(changeset)}

      {:error, why} ->
        {:error, why}
    end
  end

  defp explain(name, env) do
    with %{} = test_case <-
           Enum.find(env.assigns[:cases] || [], &(&1.name == name)) ||
             {:error, "no case named #{inspect(name)}"},
         %{} = result <-
           Map.get(env.assigns[:latest] || %{}, test_case.id) ||
             {:error, "#{name} has not run yet"} do
      {:ok,
       "outcome: #{result.outcome}\n" <>
         Context.json(Map.take(result, [:details, :assertions, :error]))}
    end
  end
end

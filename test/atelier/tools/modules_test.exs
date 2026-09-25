defmodule Atelier.Tools.ModulesTest do
  @moduledoc """
  The shipped tool registry: a list of modules in config is the whole thing.
  """

  # Config is process-global, so these cannot run alongside a test that reads
  # the tool list.
  use ExUnit.Case, async: false

  alias Atelier.Tools.Modules

  defmodule Weather do
    @behaviour Atelier.Tool

    @impl true
    def name, do: "weather"
    @impl true
    def inputs, do: ["city"]
    @impl true
    def output, do: %{"type" => "string"}
    @impl true
    def run(%{"city" => "Atlantis"}, _context), do: raise("no such place")
    def run(%{"city" => city}, context), do: {:ok, "Sunny in #{city} (#{context[:unit]})"}
  end

  defmodule Shaped do
    @behaviour Atelier.Tool

    @impl true
    def name, do: "shaped"
    @impl true
    def inputs, do: []
    @impl true
    def output, do: %{"type" => "string"}
    @impl true
    def run(_args, _context), do: {:ok, "plain"}
    @impl true
    def build(contract), do: {:built, contract["name"]}
  end

  defmodule NotATool do
  end

  setup do
    previous = Application.get_env(:atelier, :tools)
    on_exit(fn -> restore(:tools, previous) end)
    :ok
  end

  defp restore(key, nil), do: Application.delete_env(:atelier, key)
  defp restore(key, value), do: Application.put_env(:atelier, key, value)

  describe "with modules listed" do
    setup do
      Application.put_env(:atelier, :tools, [Weather, Shaped])
      :ok
    end

    test "each module's name is an implemented tool" do
      assert Modules.implementations() == ["shaped", "weather"]
      assert Modules.implemented?("weather")
      refute Modules.implemented?("forecast")
      assert Modules.implementation("weather") == Weather
      assert Modules.implementation("forecast") == nil
    end

    test "the declaration is what the module says it reads and returns" do
      assert Modules.declaration("weather") == %{inputs: ["city"], output: %{"type" => "string"}}
      assert Modules.declaration("forecast") == nil
    end

    test "invoke runs the module's run/2 with the call site's context" do
      assert Modules.invoke("weather", %{"city" => "Lisbon"}, %{unit: "C"}) ==
               {:ok, "Sunny in Lisbon (C)"}
    end

    test "a tool that raises is a result, not a crash" do
      assert Modules.invoke("weather", %{"city" => "Atlantis"}, %{}) == {:error, "no such place"}
    end

    test "a name nothing implements says so" do
      assert Modules.invoke("forecast", %{}, %{}) == {:error, :not_implemented}
    end

    test "nothing is wrong with a list of real tools" do
      assert Modules.problems() == []
    end
  end

  describe "with nothing listed" do
    setup do
      Application.delete_env(:atelier, :tools)
      :ok
    end

    test "no tool exists, and nothing raises" do
      assert Modules.implementations() == []
      refute Modules.implemented?("weather")
      assert Modules.problems() == []
    end
  end

  describe "problems/0" do
    test "names a listed module that is not a tool" do
      Application.put_env(:atelier, :tools, [Weather, NotATool, Missing.Module])

      assert Modules.problems() == [
               "Atelier.Tools.ModulesTest.NotATool does not implement Atelier.Tool",
               "Missing.Module does not implement Atelier.Tool"
             ]

      # The good module still works; a bad neighbour does not take it down.
      assert Modules.implementation("weather") == Weather
    end

    test "names two modules claiming one tool" do
      Application.put_env(:atelier, :tools, [Weather, Weather])
      assert [problem] = Modules.problems()
      assert problem =~ ~s("weather" is claimed by)
    end
  end

  describe "check_args/2" do
    @schema %{
      "type" => "object",
      "properties" => %{"a" => %{"type" => "integer"}},
      "required" => ["a"],
      "additionalProperties" => false
    }

    test "accepts the required keys, with string or atom names" do
      assert Modules.check_args(%{"a" => 1}, @schema) == :ok
      assert Modules.check_args(%{a: 1}, @schema) == :ok
    end

    test "names a missing required argument" do
      assert {:error, message} = Modules.check_args(%{"b" => 2}, @schema)
      assert message =~ "missing required argument(s): a"
    end

    test "refuses an unknown key only when the schema is closed" do
      assert {:error, message} = Modules.check_args(%{"a" => 1, "z" => 9}, @schema)
      assert message =~ "unexpected argument(s): z"
      assert Modules.check_args(%{"a" => 1, "z" => 9}, %{"required" => ["a"]}) == :ok
    end

    test "a contract with no schema accepts anything" do
      assert Modules.check_args(%{anything: 1}, nil) == :ok
    end

    test "arguments have to be an object" do
      assert {:error, _} = Modules.check_args("nope", @schema)
    end
  end
end

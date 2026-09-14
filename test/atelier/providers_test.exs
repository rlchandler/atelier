defmodule Atelier.ProvidersTest do
  @moduledoc """
  The table that turns a provider name off a definition into something that can
  spend money.

  A definition names its provider as a string, and that string came out of a
  database — edited in a browser, restored from a backup, pushed from another
  environment. What is defended here is that the string is only ever a lookup
  key: it selects from a table in config, and a name that is not in the table
  gets nothing.
  """

  use ExUnit.Case, async: false

  alias Atelier.Providers

  setup do
    previous = Application.get_env(:atelier, :providers)
    on_exit(fn -> Application.put_env(:atelier, :providers, previous) end)

    Application.put_env(:atelier, :providers,
      withkey: [module: SomeModule, api_key: "sk-live"],
      fromenv: [module: SomeModule, api_key: {:system, "ATELIER_TEST_KEY"}],
      frommfa: [module: SomeModule, api_key: {__MODULE__, :a_key, []}],
      emptykey: [module: SomeModule, api_key: ""],
      nokey: [module: SomeModule, endpoint: "http://localhost:11434"]
    )

    :ok
  end

  def a_key, do: "sk-from-mfa"

  describe "looking one up" do
    test "by the string a definition carries" do
      assert Providers.config("withkey")[:module] == SomeModule
    end

    test "a name nothing configured is nil, not an error" do
      # "this node cannot build that" is an answer the review screen and the
      # runtime both want in words.
      refute Providers.config("cohere")
      refute Providers.config(nil)
    end

    test "a name no atom exists for does not mint one" do
      # `to_atom` on a value out of a database is how a table fills with atoms
      # somebody else chose.
      refute Providers.config("definitely-not-an-existing-atom-93b2f")
    end
  end

  describe "the credential" do
    test "a literal, an environment variable, or a call" do
      System.put_env("ATELIER_TEST_KEY", "sk-from-env")
      on_exit(fn -> System.delete_env("ATELIER_TEST_KEY") end)

      assert Providers.api_key(Providers.config("withkey")) == "sk-live"
      assert Providers.api_key(Providers.config("fromenv")) == "sk-from-env"
      assert Providers.api_key(Providers.config("frommfa")) == "sk-from-mfa"
    end

    test "is read when it is asked for, not when the table was written" do
      # A release built without the variable and started with it has to work,
      # which is the ordinary deployment shape.
      System.delete_env("ATELIER_TEST_KEY")
      refute Providers.api_key(Providers.config("fromenv"))

      System.put_env("ATELIER_TEST_KEY", "arrived-later")
      on_exit(fn -> System.delete_env("ATELIER_TEST_KEY") end)

      assert Providers.api_key(Providers.config("fromenv")) == "arrived-later"
    end
  end

  describe "available?/1" do
    test "configured and holding a credential" do
      assert Providers.available?("withkey")
    end

    test "configured and needing none" do
      # A local Ollama, said by omitting the key rather than by a flag.
      assert Providers.available?("nokey")
    end

    test "configured with an empty credential is not available" do
      # The case that matters: a provider listed in the table on every node, and
      # the key present on only some of them.
      refute Providers.available?("emptykey")
    end

    test "an environment variable that is not set is not available" do
      System.delete_env("ATELIER_TEST_KEY")
      refute Providers.available?("fromenv")
    end

    test "not configured at all" do
      refute Providers.available?("cohere")
      refute Providers.available?(nil)
    end
  end
end

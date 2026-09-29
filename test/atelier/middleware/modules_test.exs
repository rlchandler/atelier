defmodule Atelier.Middleware.ModulesTest do
  @moduledoc """
  The shipped middleware registry: the runtime's catalog, plus the host's
  additions.
  """

  use ExUnit.Case, async: false

  alias Atelier.Middleware.Modules

  defmodule Audit do
  end

  # A runtime whose framework has no middleware concept: it does not implement
  # the optional callback at all.
  defmodule RuntimeWithoutMiddleware do
    @behaviour Atelier.Runtime

    @impl Atelier.Runtime
    def capabilities, do: %{modes: [:replay], interrupts: false}

    @impl Atelier.Runtime
    def run(_definition, _input, _opts \\ []), do: {:error, :not_implemented}
  end

  setup do
    previous = Application.get_env(:atelier, :middleware)
    runtime = Application.get_env(:atelier, :runtime)

    on_exit(fn ->
      restore(previous)
      Application.put_env(:atelier, :runtime, runtime)
    end)

    :ok
  end

  defp restore(nil), do: Application.delete_env(:atelier, :middleware)
  defp restore(value), do: Application.put_env(:atelier, :middleware, value)

  test "the runtime's catalog is registered under each short name" do
    Application.delete_env(:atelier, :middleware)

    # A name is its last segment, which is what a definition says and a person
    # reads. Which module each name *is* depends on the configured framework, so
    # that assertion belongs to the adapter — see `Atelier.Sagents.CatalogTest`.
    assert Modules.implemented?("Summarization")
    assert Modules.implemented?("Observability")
    refute Modules.implemented?("Sagents.Middleware.Summarization")
    assert "ConversationTitle" in Modules.implementations()
  end

  test "a host adds its own as a bare module or a full entry" do
    Application.put_env(:atelier, :middleware,
      Audit: Audit,
      Structured: [
        module: Audit,
        description: "Reads a field.",
        mutates_state: true,
        options: [%{"name" => "field"}]
      ]
    )

    assert Modules.implementation("Audit") == Audit
    assert Modules.implementation("Structured") == Audit

    assert %{description: "Reads a field.", mutates_state: true, options: [%{"name" => "field"}]} =
             Modules.entries()["Structured"]

    assert %{description: nil, mutates_state: false, options: []} = Modules.entries()["Audit"]
    assert "Audit" in Modules.implementations()
  end

  test "a host entry under a shipped name replaces it" do
    Application.put_env(:atelier, :middleware, Summarization: Audit)
    assert Modules.implementation("Summarization") == Audit
  end

  test "every shipped entry carries a description, so seeding writes a real contract" do
    Application.delete_env(:atelier, :middleware)

    for {name, entry} <- Modules.entries() do
      assert is_binary(entry.description) and entry.description != "",
             "#{name} has no description"
    end
  end

  describe "where the catalog comes from" do
    test "the runtime declares it, not this library" do
      # Middleware is a framework's own idea, so the list follows the adapter.
      # A runtime that has no such concept contributes nothing, and the host's
      # own entries are all that remain.
      Application.put_env(:atelier, :runtime, RuntimeWithoutMiddleware)
      Application.put_env(:atelier, :middleware, Audit: Audit)

      assert Map.keys(Modules.entries()) == ["Audit"]
      refute Modules.implemented?("Summarization")
      assert Modules.implementation("Audit") == Audit
    end

    test "a host still adds to a runtime that has no catalog" do
      Application.put_env(:atelier, :runtime, RuntimeWithoutMiddleware)
      Application.delete_env(:atelier, :middleware)

      assert Modules.entries() == %{}
      assert Modules.implementations() == []
    end
  end
end

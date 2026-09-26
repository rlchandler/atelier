defmodule Atelier.ResolverTest do
  @moduledoc """
  Where a definition comes from, now that there is one place it can come from.

  Prompts live in the database and arrive by migration. What is left to defend
  is that importing is idempotent and byte-faithful, that a model is built from
  the definition and the provider table alone, and that resolving reads the
  database, then this node's last-known copy, and then fails loudly rather than
  quietly running something nobody published.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Definition
  alias Atelier.Seed, as: Definitions

  @bundle Path.expand("../support/seed/bundle.json", __DIR__)

  setup do
    Atelier.Seed.seed()
    :ok
  end

  describe "the keys" do
    test "no imported definition carries an API key" do
      for key <- Definitions.agent_keys() do
        encoded =
          key
          |> Atelier.published_definition()
          |> Atelier.definition_to_map()
          |> Jason.encode!()

        refute encoded =~ ~r/api[_-]?key/i
      end
    end
  end

  describe "importing the bundle" do
    test "records every agent as version 1, published and live" do
      # The migration has already done this; importing again writes nothing and
      # leaves what is there alone, which is what makes it safe to call.
      result = Atelier.Migration.import_bundle(@bundle)
      assert result.written == []
      assert result.drafted == []

      for key <- Definitions.agent_keys() do
        agent = Atelier.agent(key)
        assert agent.active_version_id

        [version] = Atelier.versions(key)
        assert version.version == 1
        assert version.status == "published"
        assert version.origin == "imported"
      end
    end

    test "is idempotent — importing twice does not create a second version" do
      second = Atelier.Migration.import_bundle(@bundle)

      assert second.written == []
      assert Definitions.conversation_key() in second.skipped
      assert length(Atelier.versions(Definitions.conversation_key())) == 1
    end

    test "stores each definition byte for byte from the bundle" do
      key = Definitions.conversation_key()

      bundled =
        @bundle
        |> File.read!()
        |> Jason.decode!()
        |> Map.fetch!("agents")
        |> Enum.find(&(&1["definition"]["agent_key"] == key))

      assert Atelier.definition_to_map(Atelier.published_definition(key)) ==
               bundled["definition"]

      # And the hash beside it agrees with what it is a hash of, which is what
      # every later comparison — an approval, a conflict check — rests on.
      assert Atelier.published_version(key).content_hash ==
               Atelier.content_hash(Atelier.published_definition(key))
    end
  end

  describe "building a model from a definition" do
    test "the library builds one from the provider table, asking this app nothing" do
      # The job the deleted `AtelierAdapters.LLM` used to do. The definition
      # says grok; `config :atelier, providers:` says that means ChatOpenAI at
      # x.ai; no application code is involved.
      {:ok, model} =
        Atelier.Runtime.Sagents.chat_model_for(
          Atelier.published_definition("infra_build:run-plan"),
          []
        )

      assert model.__struct__ == LangChain.ChatModels.ChatOpenAI
      assert model.model == "grok-4.3"
      assert model.endpoint == "https://api.x.ai/v1/chat/completions"
    end

    test "an output schema on the definition becomes structured output" do
      # This used to need the caller to pass `json_schema` through model_opts,
      # so a step that worked in the builder could come back as prose in
      # production. The definition already said it; now the model does too.
      definition = Atelier.published_definition("onboarding:user_base_analysis")
      assert definition.output_schema["name"] == "onboarding_step"

      {:ok, model} = Atelier.Runtime.Sagents.chat_model_for(definition, [])

      assert model.json_response
      assert model.json_schema == definition.output_schema
    end

    test "a provider this node has no entry for is an error, not a crash" do
      definition = Atelier.published_definition(Definitions.conversation_key())
      unreachable = %{definition | model: %{"provider" => "cohere", "model" => "command"}}

      assert {:error, {:no_provider, "cohere"}} =
               Atelier.Runtime.Sagents.chat_model_for(unreachable, [])
    end
  end

  describe "Atelier.definition/1 — where a definition comes from" do
    test "returns the stored definition" do
      key = Definitions.conversation_key()

      assert Atelier.content_hash(Atelier.definition(key)) ==
               Atelier.content_hash(Atelier.published_definition(key))
    end

    test "raises and names migrations when the agent is not in the database" do
      # Every agent arrives by migration, so the missing state has to be made
      # deliberately here — and on a deployed system it means one thing.
      key = Definitions.conversation_key()

      Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM atelier_agents WHERE key = $1", [
        key
      ])

      Atelier.invalidate_all()
      refute Atelier.agent(key)

      assert_raise RuntimeError, ~r/migrations have run/, fn -> Atelier.definition(key) end
    end

    test "serves the last known definition when the database stops answering" do
      key = Definitions.conversation_key()

      # Warm the cache from the database, then make the database unusable.
      resolved = Atelier.definition(key)
      original_repo = Application.get_env(:atelier, :repo)
      on_exit(fn -> Application.put_env(:atelier, :repo, original_repo) end)
      Application.put_env(:atelier, :repo, Atelier.NoSuchRepo)

      assert Atelier.content_hash(Atelier.definition(key)) == Atelier.content_hash(resolved)
    end

    test "raises when there is neither a database nor a cache" do
      # The alternative was a copy of the prompt in code, which meant two
      # answers to "what is this agent" and no way to tell which one ran.
      original_repo = Application.get_env(:atelier, :repo)
      on_exit(fn -> Application.put_env(:atelier, :repo, original_repo) end)
      Application.put_env(:atelier, :repo, Atelier.NoSuchRepo)

      assert_raise RuntimeError, fn ->
        Atelier.definition(Definitions.conversation_key())
      end
    end
  end
end

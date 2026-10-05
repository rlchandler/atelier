defmodule Atelier.ImportTest do
  @moduledoc """
  Getting agents into a database, and what an import may not do.

  The import migration is how every environment starts identical, so the
  interesting assertions are about a database built from nothing: that it ends
  up with the agents, the chain with its gate, and the contracts — and that
  running the same import again neither doubles anything nor rewrites what
  production is running.
  """

  use Atelier.Test.DataCase, async: false

  @bundle Atelier.Test.Seed.bundle_path()

  @author Atelier.actor("ryan", permissions: [:view, :draft, :approve, :publish])

  # The seed plays the migrations: the database starts with everything, and the
  # empty state has to be made on purpose. Removing the rows is exactly what a
  # migration's own `down` does.
  setup do
    Atelier.Test.Seed.seed()
    :ok
  end

  defp empty_atelier! do
    for table <- ~w(atelier_test_cases atelier_fixtures atelier_agent_versions atelier_agents
                    atelier_composition_versions atelier_compositions atelier_tool_contracts
                    atelier_middleware_contracts) do
      Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM #{table}", [])
    end

    Atelier.invalidate_all()
  end

  describe "a database built from nothing" do
    setup do
      empty_atelier!()
      :ok
    end

    test "a bundle that fails part way through writes nothing at all" do
      # An import is one act from the caller's side, and it was several
      # statements: a bundle that wrote its agents and then failed left a
      # database no retry could reconcile, because the retry finds those agents
      # already there and skips them.
      #
      # The second entry's key is longer than the column, so its insert raises
      # while the first one's has already landed. A duplicate key would not do
      # it: the writer looks for an existing agent first and skips, which is
      # what makes a re-import safe.
      entry = fn key ->
        %{
          "definition" => %{
            "format_version" => 1,
            "agent_key" => key,
            "name" => key,
            "system_prompt" => "hello",
            "model" => %{"provider" => "grok", "model" => "grok-4.3"}
          }
        }
      end

      too_long = String.duplicate("x", 300)

      bundle =
        Jason.encode!(%{
          "kind" => "atelier_bundle",
          "format_version" => 1,
          "agents" => [entry.("first_agent"), entry.(too_long)]
        })

      # SQLite does not enforce a column's length, so there the same limit is a
      # trigger — what is under test is that the failure takes the whole import
      # with it, not how the database noticed.
      error =
        case Atelier.Dialect.for(Atelier.TestRepo) do
          Atelier.Dialect.SQLite ->
            Atelier.TestRepo.query!("""
            CREATE TRIGGER atelier_agents_key_length BEFORE INSERT ON atelier_agents
            WHEN length(NEW.key) > 255 BEGIN SELECT RAISE(ABORT, 'key too long'); END
            """)

            Exqlite.Error

          _ ->
            Postgrex.Error
        end

      assert_raise error, fn -> Atelier.Migration.import_bundle(bundle) end

      assert Atelier.agent("first_agent") == nil
      assert Atelier.agent(too_long) == nil
    end

    test "the frozen bundle fills it" do
      result = Atelier.Migration.import_bundle(@bundle)

      assert result.skipped == []
      assert result.drafted == []
      assert result.replaced == []

      for key <- Atelier.Test.Seed.agent_keys() do
        agent = Atelier.agent(key)
        assert agent, "#{key} did not arrive"
        assert agent.active_version_id

        [version] = Atelier.versions(key)
        assert version.version == 1
        assert version.status == "published"
      end
    end

    test "the chain is not the bundle's job any more" do
      # It moved to a migration of its own, where its steps are readable. A
      # bundle that still carried one would be a second source for the same
      # chain, and the two would disagree the first time either changed.
      Atelier.Migration.import_bundle(@bundle)

      refute Atelier.composition("infra_build")
    end

    test "the contracts arrive with it" do
      Atelier.Migration.import_bundle(@bundle)

      assert Atelier.tools() != []
      assert Atelier.middleware() != []
    end

    test "an agent's cases arrive with it" do
      Atelier.Migration.import_bundle(@bundle)

      key = Atelier.Test.Seed.onboarding_key("user_base_analysis")
      assert Atelier.test_cases(Atelier.agent(key).id) != []
    end

    test "importing twice writes nothing the second time" do
      Atelier.Migration.import_bundle(@bundle)
      before = length(Atelier.agents())

      second = Atelier.Migration.import_bundle(@bundle)

      assert second.written == []
      assert second.skipped != []
      assert length(Atelier.agents()) == before
      assert length(Atelier.versions(Atelier.Test.Seed.conversation_key())) == 1
    end
  end

  describe "an import that meets something already there" do
    setup do
      # A published edit, the way production would have one.
      key = Atelier.Test.Seed.conversation_key()
      agent = Atelier.agent(key)
      live = Atelier.published_definition(key)

      version =
        Atelier.Test.version(agent, %{live | system_prompt: "Edited here."}, status: "published")

      Atelier.Test.make_live(agent, version)
      Atelier.invalidate_all()

      %{key: key, agent: Atelier.agent(key)}
    end

    test "leaves it alone by default, and says which it left", %{key: key} do
      result = Atelier.Migration.import_bundle(@bundle)

      assert key in result.skipped
      assert Atelier.published_definition(key).system_prompt == "Edited here."
    end

    test "lands the incoming definition as a draft when asked", %{key: key, agent: agent} do
      {:ok, result} = Atelier.import_bundle(File.read!(@bundle), on_conflict: :draft)

      assert key in result.drafted

      # The live version is untouched: what production runs does not change
      # because somebody restored a backup.
      assert Atelier.published_definition(key).system_prompt == "Edited here."

      draft = Atelier.draft(Atelier.agent(agent.key))
      assert draft.status == "draft"
      assert {:ok, incoming} = Atelier.definition_from_map(draft.definition)
      refute incoming.system_prompt == "Edited here."
    end

    test "importing the same bundle twice opens one draft, not two", %{key: key, agent: agent} do
      # A restore retried, or a sync on a schedule. The second pass has nothing
      # new to say, and burying the draft under an identical one would make the
      # review harder for no reason.
      {:ok, first} = Atelier.import_bundle(File.read!(@bundle), on_conflict: :draft)
      assert key in first.drafted

      {:ok, again} = Atelier.import_bundle(File.read!(@bundle), on_conflict: :draft)
      refute key in again.drafted
      assert key in again.skipped

      assert length(Atelier.versions(agent.key)) == 3
    end

    test "an open draft is left alone under skip", %{agent: agent, key: key} do
      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, mine} = Atelier.draft_definition(agent)
      {:ok, _} = Atelier.save_draft(draft, %{mine | name: "Mine"}, @author)

      result = Atelier.Migration.import_bundle(@bundle)

      assert key in result.skipped
      assert {:ok, %{name: "Mine"}} = Atelier.draft_definition(Atelier.agent(key))
    end

    test "under draft it becomes the open draft, and says whose it replaced", %{
      key: key,
      agent: agent
    } do
      {:ok, draft} = Atelier.open_draft(agent, @author)
      {:ok, mine} = Atelier.draft_definition(agent)
      {:ok, _} = Atelier.save_draft(draft, %{mine | name: "Mine"}, @author)

      {:ok, result} = Atelier.import_bundle(File.read!(@bundle), on_conflict: :draft)

      # Reported apart from a plain draft, because a person had work open and
      # now does not.
      assert key in result.replaced
      refute key in result.drafted

      assert {:ok, incoming} = Atelier.draft_definition(Atelier.agent(key))
      refute incoming.name == "Mine"

      # And what it replaced is recoverable: a draft becomes a new version row,
      # so the one it superseded is still in the agent's history rather than
      # overwritten in place.
      superseded =
        key
        |> Atelier.versions()
        |> Enum.filter(&(&1.status == "draft"))
        |> Enum.map(&Atelier.definition_from_map(&1.definition))

      assert Enum.any?(superseded, &match?({:ok, %{name: "Mine"}}, &1))
    end

    test "the draft it lands goes through the ordinary review path", %{key: key, agent: agent} do
      {:ok, _} = Atelier.import_bundle(File.read!(@bundle), on_conflict: :draft)

      {:ok, cr} = Atelier.propose(Atelier.agent(agent.key), @author, %{title: "Take the import"})
      {:ok, cr} = Atelier.approve(cr, Atelier.actor("sam", permissions: [:approve]))
      {:ok, _} = Atelier.publish(cr, @author)

      refute Atelier.published_definition(key).system_prompt == "Edited here."
    end
  end

  describe "what it refuses" do
    test "a bundle from a format this build does not know" do
      later =
        Jason.encode!(%{"kind" => "atelier_bundle", "format_version" => 99, "agents" => []})

      assert {:error, {:unsupported_format, 99, _}} = Atelier.import_bundle(later)

      assert_raise ArgumentError, ~r/format v99/, fn ->
        Atelier.Migration.import_bundle(later)
      end
    end

    test "something that is not a bundle" do
      assert {:error, :not_a_bundle} = Atelier.import_bundle(Jason.encode!(%{"kind" => "other"}))
    end
  end

  describe "removal" do
    test "takes back exactly what the bundle put there" do
      # What makes a migration's `down` real rather than `:ok`.
      empty_atelier!()
      Atelier.Migration.import_bundle(@bundle)
      assert Atelier.agents() != []

      Atelier.Migration.remove_bundle(@bundle)

      assert Atelier.agents() == []
      assert Atelier.composition("infra_build") == nil
    end
  end
end

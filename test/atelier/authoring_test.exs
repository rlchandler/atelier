defmodule Atelier.AuthoringTest do
  @moduledoc """
  The builder authors a new agent as a draft
  held by its author, and the first publish goes through a change request.
  """

  use Atelier.Test.DataCase, async: false

  @author Atelier.actor("ryan", name: "Ryan", permissions: [:view, :draft, :approve, :publish])
  @reviewer Atelier.actor("sam", name: "Sam", permissions: [:view, :draft, :approve, :publish])
  @viewer Atelier.actor("kim", permissions: [:view])

  setup do
    Atelier.Test.Seed.seed()
    # The locked middleware a new draft starts with comes from the catalog.
    Atelier.seed_middleware_contracts()
    Atelier.Test.install_stub_runtime()
    :ok
  end

  describe "creating" do
    test "makes an agent with no live version and a draft held by the author" do
      {:ok, agent, draft} =
        Atelier.create_agent(
          %{
            key: "support:triage",
            name: "Support triage",
            system_prompt: "You triage.",
            provider: "anthropic",
            model_name: "claude-sonnet-5"
          },
          @author
        )

      assert agent.origin == "authored"
      assert is_nil(agent.active_version_id)
      assert agent.draft_version_id == draft.id
      assert agent.draft_held_by == "ryan"
      assert draft.status == "draft" and draft.version == 1 and draft.origin == "authored"

      {:ok, definition} = Atelier.definition_from_map(draft.definition)
      assert definition.system_prompt == "You triage."
      assert definition.model == %{"provider" => "anthropic", "model" => "claude-sonnet-5"}
      # Nothing is injected: the capture middleware is the runtime's, so an
      # authored agent starts with exactly what its author asked for.
      assert definition.middleware == []

      assert is_nil(Atelier.published_definition("support:triage"))
      assert Atelier.agent("support:triage").id == agent.id
    end

    test "refuses a key a host could not ask for, and a key that exists" do
      assert {:error, {:invalid_key, "Support Triage"}} =
               Atelier.create_agent(%{key: "Support Triage"}, @author)

      assert {:error, {:exists, "conversation"}} =
               Atelier.create_agent(%{key: "conversation"}, @author)

      assert {:error, :forbidden} = Atelier.create_agent(%{key: "ok"}, @viewer)
    end

    test "resolves to the caller's fallback until something is published" do
      {:ok, _agent, _draft} = Atelier.create_agent(%{key: "support:triage"}, @author)

      fallback = Atelier.Definition.new!(agent_key: "support:triage", system_prompt: "code")

      assert Atelier.definition("support:triage", fallback: fn -> fallback end).system_prompt ==
               "code"
    end
  end

  describe "duplicating" do
    test "copies what makes the source behave and none of its history" do
      source = Atelier.published_definition("conversation")

      {:ok, agent, draft} =
        Atelier.create_agent(%{key: "conversation-copy", name: "A copy"}, @author, from: source)

      {:ok, definition} = Atelier.definition_from_map(draft.definition)
      assert definition.system_prompt == source.system_prompt
      assert definition.model == source.model
      assert definition.tools == source.tools
      assert definition.context_variables == source.context_variables
      assert definition.agent_key == "conversation-copy"
      assert definition.name == "A copy"

      assert length(Atelier.versions("conversation-copy")) == 1
      assert Atelier.runs(agent.id) == []
      assert Atelier.test_cases(agent.id) == []
    end
  end

  describe "the first publish" do
    test "goes through a change request whose diff shows everything as new" do
      {:ok, agent, draft} =
        Atelier.create_agent(
          %{key: "support:triage", system_prompt: "You triage tickets."},
          @author
        )

      {:ok, fixture} =
        Atelier.create_fixture(
          %{
            agent_id: agent.id,
            name: "a ticket",
            input: %{"messages" => [%{"role" => "user", "content" => "My deploy failed."}]}
          },
          Atelier.Test.author()
        )

      # Runnable from the first draft.
      {:ok, definition} = Atelier.definition_from_map(draft.definition)
      {:ok, run} = Atelier.run(agent.id, definition, fixture)
      assert run.status == "completed"

      {:ok, cr} = Atelier.propose(Atelier.agent(agent.key), @author, %{title: "Publish v1"})
      assert is_nil(cr.base_version_id)

      diff = Atelier.review_diff(cr)
      assert "system_prompt" in diff["changed"]
      refute diff["identical"]

      {:ok, cr} = Atelier.approve(cr, @reviewer)
      assert [] = Atelier.blockers(cr, @author)
      {:ok, _cr} = Atelier.publish(cr, @author)

      published = Atelier.published_definition("support:triage")
      assert published.system_prompt == "You triage tickets."
      assert Atelier.agent("support:triage").active_version_id

      assert Atelier.definition("support:triage", fallback: fn -> raise "not needed" end).system_prompt =~
               "triage"
    end
  end

  describe "archiving" do
    test "is allowed while nothing is published, and takes the draft with it" do
      {:ok, agent, draft} = Atelier.create_agent(%{key: "mistake"}, @author)

      assert {:error, :forbidden} = Atelier.archive_agent(agent, @viewer)
      {:ok, archived} = Atelier.archive_agent(agent, @author)

      assert archived.archived_at
      assert is_nil(archived.draft_version_id)

      assert Atelier.versions("mistake") == [] or
               Enum.all?(Atelier.versions("mistake"), &(&1.id != draft.id))

      refute Enum.any?(Atelier.agents(), &(&1.key == "mistake"))
    end

    test "is refused once a version is published" do
      agent = Atelier.agent("conversation")
      assert {:error, :published} = Atelier.archive_agent(agent, @author)
    end
  end

  describe "a transfer of an unknown key" do
    test "creates the agent as authored, with the transfer as its draft" do
      definition =
        Atelier.Definition.new!(agent_key: "from-staging", system_prompt: "Hello from staging.")

      {:ok, %{version: version}} =
        Atelier.land_envelope(definition, %{environment: "staging", version: 3, hash: "abc"})

      agent = Atelier.agent("from-staging")
      assert agent.origin == "authored"
      assert agent.draft_version_id == version.id
      assert version.origin == "transferred" and version.status == "draft"
    end
  end
end

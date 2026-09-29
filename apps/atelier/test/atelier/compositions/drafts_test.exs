defmodule Atelier.Compositions.DraftsTest do
  @moduledoc """
  Authoring a composition, editing its draft, and the two things a draft must
  never do: publish itself, or lose a node's identity when somebody reorders
  the arrangement.
  """

  use Atelier.Test.DataCase, async: false

  alias Atelier.Compositions
  alias Atelier.Patterns.Chain.Steps
  alias Atelier.Test.Seed

  @author Atelier.actor("ryan", permissions: [:view, :draft, :execute, :publish])
  @viewer Atelier.actor("sam", permissions: [:view])
  @reviewer Atelier.actor("sam", permissions: [:view, :draft, :approve, :publish])

  setup do
    Seed.seed()
    :ok
  end

  defp authored do
    []
    |> Steps.add(Seed.conversation_key(), "Outline")
    |> Steps.add(Seed.conversation_key(), "Draft")
  end

  defp author!(key) do
    {:ok, composition, draft} =
      Compositions.author(
        %{key: key, name: "A composition", pattern: "chain", authored: authored()},
        @author
      )

    {composition, draft}
  end

  # The only way to a live version: a request, somebody else's approval, then
  # publish. Nothing here activates a draft by hand, because nothing may.
  defp publish!(composition) do
    {:ok, request} = Atelier.propose(composition, @author, %{title: "Ship it"})
    {:ok, request} = Atelier.approve(request, @reviewer)
    {:ok, _request} = Atelier.publish(request, @author)

    Compositions.active_version(composition.key)
  end

  describe "authoring" do
    test "lands a draft and no live version" do
      {composition, draft} = author!("authored")

      assert composition.draft_version_id == draft.id
      assert composition.active_version_id == nil
      assert draft.status == "draft"
      assert draft.version == 1

      assert Enum.map(Compositions.authored(draft), & &1["label"]) == ["Outline", "Draft"]
    end

    test "a viewer cannot author one, and a taken key is refused" do
      assert {:error, :forbidden} =
               Compositions.author(%{key: "nope", authored: authored()}, @viewer)

      {_composition, _draft} = author!("taken")

      assert {:error, {:exists, "taken"}} =
               Compositions.author(%{key: "taken", authored: authored()}, @author)
    end
  end

  describe "editing a draft" do
    test "a reordered chain keeps every node's id, and rereads its new neighbour" do
      {_composition, draft} = author!("reordered")

      [first, second] = Compositions.authored(draft)
      ids = Enum.map([first, second], & &1["id"])

      moved =
        Compositions.edit("chain", [first, second], :move, %{
          "position" => 2,
          "direction" => :up
        })

      {:ok, draft} = Compositions.save_draft(draft, moved, @author)
      nodes = Atelier.Compositions.Topology.nodes(draft.topology)

      # The identity survived the move, which is the whole reason a node has an
      # id rather than a position.
      assert Enum.map(nodes, & &1["id"]) == Enum.reverse(ids)
      assert Enum.map(nodes, & &1["label"]) == ["Draft", "Outline"]

      # And the hand-off followed the order rather than the node: whichever step
      # is first reads the run's own messages, and the one after it reads what
      # has been written.
      assert [%{"reads" => ["messages"]}, %{"reads" => "accumulate"}] = nodes
    end

    test "settings from a form land on the node they name" do
      {_composition, draft} = author!("settings")

      edited =
        Compositions.edit("chain", Compositions.authored(draft), :settings, %{
          "position" => 2,
          "gate" => "approval",
          "verify" => "plan",
          "repair_max" => "3",
          "pin" => "live"
        })

      {:ok, draft} = Compositions.save_draft(draft, edited, @author)
      [_first, second] = Atelier.Compositions.Topology.nodes(draft.topology)

      assert second["gate"] == "approval"
      assert second["verify"] == "plan"
      assert second["repair"] == %{"max" => 3}

      # Following live is a choice, and a save must not quietly pin it.
      assert second["agent_version"] == nil
      assert second["follow_live"] == true
    end

    test "a published version refuses to be edited in place" do
      {composition, _draft} = author!("frozen")
      published = publish!(composition)

      assert {:error, {:not_a_draft, "published"}} =
               Compositions.save_draft(published, authored(), @author)
    end

    test "an edit that would make the arrangement illegal is refused, not stored" do
      {_composition, draft} = author!("illegal")

      # Two steps sharing one node id. The chain pattern keeps the ids it is
      # given, so both edges land on one node and every later reference — a run
      # row, a trace, a claim — would be ambiguous about which step it meant.
      id = "n_duplicate"

      broken = [
        %{"id" => id, "agent_key" => Seed.conversation_key(), "label" => "One"},
        %{"id" => id, "agent_key" => Seed.conversation_key(), "label" => "Two"}
      ]

      assert {:error, {:illegal_topology, problems}} =
               Compositions.save_draft(draft, broken, @author)

      assert problems != []
      assert length(Compositions.authored(Compositions.version(draft.id))) == 2
    end
  end

  describe "opening and discarding" do
    test "a draft from the live version, then discarded" do
      {composition, _draft} = author!("lifecycle")
      _published = publish!(composition)

      composition = Compositions.get("lifecycle")
      assert composition.draft_version_id == nil

      {:ok, reopened} = Compositions.open_draft(composition, @author)
      assert reopened.status == "draft"
      assert reopened.version == 2
      assert Enum.map(Compositions.authored(reopened), & &1["label"]) == ["Outline", "Draft"]

      # Asking again returns the one already open rather than stacking another.
      composition = Compositions.get("lifecycle")
      assert {:ok, same} = Compositions.open_draft(composition, @author)
      assert same.id == reopened.id

      {:ok, composition} = Compositions.discard_draft(composition, @author)
      assert composition.draft_version_id == nil
      assert Compositions.version(reopened.id) == nil

      # The live version is untouched by any of that.
      assert Compositions.active_version("lifecycle").status == "published"
    end

    test "a draft cannot be made live without being published" do
      {composition, draft} = author!("unpublished")

      assert {:error, :is_a_draft} = Compositions.activate(composition, draft)
    end

    test "a draft a change request proposes cannot be discarded" do
      {composition, _draft} = author!("proposed")
      {:ok, _request} = Atelier.propose(composition, @author, %{title: "Ship it"})

      assert {:error, {:proposed, _id}} =
               Compositions.discard_draft(Compositions.get("proposed"), @author)
    end
  end
end

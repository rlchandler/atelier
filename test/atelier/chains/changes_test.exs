defmodule Atelier.ChainChangesTest do
  @moduledoc """
  A chain ships the way an agent does: a draft, a change request, somebody
  else's approval, then a publish. Reordering, adding and removing steps used
  to publish at once; none of it does now.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Seed

  @author Atelier.actor("ryan",
            name: "Ryan",
            permissions: [:view, :draft, :approve, :publish]
          )
  @reviewer Atelier.actor("sam",
              name: "Sam",
              permissions: [:view, :draft, :approve, :publish]
            )
  @viewer Atelier.actor("kim", permissions: [:view])

  defmodule VerifyingHost do
    @behaviour Atelier.Chains.Host

    @impl true
    def verifications,
      do: [
        %{name: "terraform", description: "the HCL validates"},
        %{name: "plan", description: "a usable plan"}
      ]
  end

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    chain = Atelier.chain(Seed.chain_key())
    %{chain: chain, live: Atelier.chain_version(chain.key)}
  end

  defp reordered(steps) do
    [first, second | rest] = steps
    [second, first | rest]
  end

  describe "the draft" do
    test "opens from the live version and keeps every pin", %{chain: chain, live: live} do
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)

      assert draft.status == "draft"
      assert draft.version == live.version + 1

      assert Enum.map(draft.steps, &{&1["agent_key"], &1["agent_version"]}) ==
               Enum.map(live.steps, &{&1["agent_key"], &1["agent_version"]})

      # Opening again returns the same draft rather than a second one.
      assert {:ok, ^draft} = Atelier.open_chain_draft(Atelier.chain(chain.key), @author)
    end

    test "is saved in place; the live version does not move", %{chain: chain, live: live} do
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)
      {:ok, saved} = Atelier.save_chain_draft(draft, reordered(draft.steps), @author)

      assert saved.id == draft.id
      assert hd(saved.steps)["agent_key"] == Enum.at(live.steps, 1)["agent_key"]
      assert hd(saved.steps)["position"] == 1
      assert Atelier.chain_version(chain.key).id == live.id
    end

    test "a step that follows live keeps following live through a save", %{chain: chain} do
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)
      [first | rest] = draft.steps

      {:ok, saved} =
        Atelier.save_chain_draft(draft, [Map.put(first, "agent_version", nil) | rest], @author)

      # `agent_version: nil` with no `follow_live: false` means "follow live" —
      # not "pin me now", which is what a fresh step means.
      assert hd(saved.steps)["agent_version"] == nil
      assert hd(saved.steps)["follow_live"] == nil

      {:ok, again} = Atelier.save_chain_draft(saved, saved.steps, @author)
      assert hd(again.steps)["agent_version"] == nil
    end

    test "refuses to lose the last step", %{chain: chain} do
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)
      assert {:error, %Ecto.Changeset{}} = Atelier.save_chain_draft(draft, [], @author)
    end

    test "needs the draft permission", %{chain: chain} do
      assert {:error, :forbidden} = Atelier.open_chain_draft(chain, @viewer)
    end

    test "is discarded without touching the live version", %{chain: chain, live: live} do
      {:ok, _draft} = Atelier.open_chain_draft(chain, @author)
      {:ok, chain} = Atelier.discard_chain_draft(Atelier.chain(chain.key), @author)

      assert chain.draft_version_id == nil
      assert Atelier.chain_version(chain.key).id == live.id
    end
  end

  describe "a new chain" do
    test "is a chain with no live version and a version 1 draft" do
      {:ok, chain, draft} =
        Atelier.create_chain(
          %{
            key: "release_notes",
            name: "Release notes",
            steps: [%{"agent_key" => "conversation"}]
          },
          @author
        )

      assert chain.active_version_id == nil
      assert chain.draft_version_id == draft.id
      assert draft.version == 1

      assert [%{"agent_key" => "conversation", "name" => "conversation", "agent_version" => 1}] =
               draft.steps

      assert Atelier.chain_version("release_notes") == nil
    end

    test "refuses a bad key, a taken key, and no steps" do
      assert {:error, {:invalid_key, "Bad Key"}} =
               Atelier.create_chain(
                 %{key: "Bad Key", steps: [%{"agent_key" => "conversation"}]},
                 @author
               )

      assert {:error, {:exists, "infra_build"}} =
               Atelier.create_chain(
                 %{key: "infra_build", steps: [%{"agent_key" => "conversation"}]},
                 @author
               )

      assert {:error, :no_steps} = Atelier.create_chain(%{key: "empty"}, @author)
      assert {:error, :forbidden} = Atelier.create_chain(%{key: "x", steps: [%{}]}, @viewer)
    end
  end

  describe "the change request" do
    setup %{chain: chain} do
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)
      {:ok, _draft} = Atelier.save_chain_draft(draft, reordered(draft.steps), @author)
      chain = Atelier.chain(chain.key)
      {:ok, cr} = Atelier.propose(chain, @author, %{title: "Generate before listing"})
      %{chain: chain, cr: cr}
    end

    test "records the chain, the candidate, and the base", %{chain: chain, cr: cr} do
      assert cr.subject == "chain"
      assert cr.chain_id == chain.id
      assert cr.agent_id == nil
      assert cr.candidate_version_id == chain.draft_version_id
      assert cr.base_version_id == chain.active_version_id
      assert [cr] == Atelier.change_requests_for(Atelier.Subject.chain(chain))
      assert [%{type: "opened"}] = Atelier.change_request_events(cr)
    end

    test "reads as a diff of steps, in words", %{cr: cr} do
      diff = Atelier.review_diff(cr)
      refute diff["identical"]
      assert Enum.any?(diff["changed"], &String.starts_with?(&1, "steps reordered:"))
      assert length(diff["to"]) == length(diff["from"])
    end

    test "the author cannot approve it; a reviewer can", %{cr: cr} do
      assert {:error, :author_cannot_approve} = Atelier.approve(cr, @author)
      assert {:ok, %{status: "approved"}} = Atelier.approve(cr, @reviewer)
    end

    test "the draft cannot be discarded out from under the request", %{chain: chain, cr: cr} do
      assert {:error, {:proposed, id}} = Atelier.discard_chain_draft(chain, @author)
      assert id == cr.id

      {:ok, _} = Atelier.withdraw(cr, @author)
      assert {:ok, _chain} = Atelier.discard_chain_draft(Atelier.chain(chain.key), @author)
    end

    test "the stored status stops being true once the candidate moves", %{chain: chain, cr: cr} do
      {:ok, cr} = Atelier.approve(cr, @reviewer)
      assert Atelier.change_request_status(cr) == "approved"

      draft = Atelier.chain_draft(chain)
      {:ok, _} = Atelier.save_chain_draft(draft, reordered(draft.steps), @author)

      cr = Atelier.change_request(cr.id)
      assert cr.status == "approved"
      assert Atelier.change_request_status(cr) == "open"
    end

    test "editing the draft after an approval unapproves it", %{chain: chain, cr: cr} do
      {:ok, _} = Atelier.approve(cr, @reviewer)
      assert Atelier.approved?(cr)

      draft = Atelier.chain_draft(chain)
      {:ok, _} = Atelier.save_chain_draft(draft, reordered(draft.steps), @author)

      refute Atelier.approved?(cr)
      assert :not_approved in Atelier.blockers(cr, @author)
    end

    test "publishing makes the candidate live and clears the draft", %{
      chain: chain,
      cr: cr,
      live: live
    } do
      {:ok, _} = Atelier.approve(cr, @reviewer)
      assert {:ok, %{status: "published"}} = Atelier.publish(cr, @author)

      chain = Atelier.chain(chain.key)
      version = Atelier.chain_version(chain.key)

      assert chain.draft_version_id == nil
      assert version.id == cr.candidate_version_id
      assert version.status == "published"
      assert version.published_by == "ryan"
      assert version.version == live.version + 1
      assert hd(version.steps)["agent_key"] == Enum.at(live.steps, 1)["agent_key"]

      # The runner now sees the new order.
      assert Atelier.chain_version(chain.key).steps |> hd() |> Map.get("position") == 1
    end

    test "is blocked until approved, and by a missing permission", %{cr: cr} do
      assert :not_approved in Atelier.blockers(cr, @author)
      assert :no_publish_permission in Atelier.blockers(cr, @viewer)
      assert {:error, {:blocked, _}} = Atelier.publish(cr, @author)
    end

    test "goes stale when the chain moves underneath it", %{chain: chain, cr: cr} do
      # Another request lands first.
      {:ok, _} = Atelier.approve(cr, @reviewer)
      {:ok, _} = Atelier.publish(cr, @author)

      chain = Atelier.chain(chain.key)
      {:ok, draft} = Atelier.open_chain_draft(chain, @author)
      {:ok, _} = Atelier.save_chain_draft(draft, reordered(draft.steps), @author)
      {:ok, second} = Atelier.propose(Atelier.chain(chain.key), @author, %{title: "Back again"})

      refute Atelier.stale?(second)

      # Pretend a third publish happened by re-pointing the chain at the first version.
      {:ok, _} =
        Atelier.activate_chain_version(
          Atelier.chain(chain.key),
          Atelier.chain_versions(chain) |> List.last()
        )

      assert Atelier.stale?(second)
    end

    test "a verification the host does not offer blocks the publish and names it", %{
      chain: chain,
      cr: cr
    } do
      # A host that has said what it checks. One that lists nothing blocks
      # nothing — it is not thereby wrong about every name.
      previous = Application.get_env(:atelier, :chain_host)
      Application.put_env(:atelier, :chain_host, VerifyingHost)
      on_exit(fn -> Application.put_env(:atelier, :chain_host, previous) end)

      draft = Atelier.chain_draft(chain)
      [first | rest] = draft.steps

      {:ok, _} =
        Atelier.save_chain_draft(draft, [Map.put(first, "verify", "vibes") | rest], @author)

      {:ok, _} = Atelier.approve(cr, @reviewer)

      assert {:unknown_verifications, [name]} =
               List.keyfind(Atelier.blockers(cr, @author), :unknown_verifications, 0)

      assert name =~ "vibes"
    end

    test "a step nothing can resolve blocks the publish and names it", %{chain: chain, cr: cr} do
      draft = Atelier.chain_draft(chain)

      {:ok, _} =
        Atelier.save_chain_draft(
          draft,
          draft.steps ++
            [%{"agent_key" => "nobody:home", "name" => "Ghost", "follow_live" => true}],
          @author
        )

      {:ok, _} = Atelier.approve(cr, @reviewer)
      blockers = Atelier.blockers(cr, @author)
      assert {:unresolvable_steps, ["Ghost"]} in blockers
    end
  end
end

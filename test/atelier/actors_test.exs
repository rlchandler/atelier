defmodule Atelier.ActorsTest do
  @moduledoc """
  Turning the ids in the audit trail back into people.

  Everything here records *who* as an opaque id, because that is the only
  identifier a library can be sure a host has. Left alone that produces a trail
  nobody can read — "Held by d5ed229e-a61c-4fa8-80f9-261062691e2a" is complete
  and useless.
  """

  use Atelier.Test.DataCase, async: false

  @ryan Atelier.actor("d5ed229e-a61c-4fa8-80f9-261062691e2a",
          name: "ryan@example.com",
          permissions: [:view, :draft, :approve, :publish]
        )

  setup do
    Atelier.Test.Seed.seed()
    :ok
  end

  describe "labels" do
    test "an unknown id is displayed as itself, which is ugly and correct" do
      assert Atelier.actor_label("nobody-has-seen-this") == "nobody-has-seen-this"
    end

    test "a remembered actor is displayed by name" do
      Atelier.remember_actor(@ryan)

      assert Atelier.actor_label(@ryan.id) == "ryan@example.com"
    end

    test "an anonymous actor is never remembered" do
      Atelier.remember_actor(Atelier.anonymous_actor())

      assert Atelier.actor_label("anonymous") == "anonymous"
    end

    test "an actor with no name is not remembered as blank" do
      Atelier.remember_actor(Atelier.actor("abc", permissions: [:view]))

      assert Atelier.actor_label("abc") == "abc"
    end

    test "the label follows the person when it changes" do
      Atelier.remember_actor(@ryan)
      Atelier.remember_actor(%{@ryan | name: "ryan@newdomain.example"})

      assert Atelier.actor_label(@ryan.id) == "ryan@newdomain.example"
    end

    test "many ids resolve in one query, because a trail is many ids" do
      Atelier.remember_actor(@ryan)

      labels = Atelier.actor_labels([@ryan.id, "stranger", nil])

      assert labels[@ryan.id] == "ryan@example.com"
      assert labels["stranger"] == "stranger"
    end
  end

  describe "remembering happens where people act" do
    test "opening a draft records who holds it, by name" do
      agent = Atelier.agent("conversation")

      {:ok, _draft} = Atelier.open_draft(agent, @ryan)

      agent = Atelier.agent("conversation")
      assert Atelier.draft_holder(agent).by == @ryan.id
      assert Atelier.actor_label(Atelier.draft_holder(agent).by) == "ryan@example.com"
    end

    test "and a bare id still works, it just has nothing to display" do
      agent = Atelier.agent("conversation")

      {:ok, _draft} =
        Atelier.open_draft(
          agent,
          Atelier.actor("just-an-id", permissions: [:view, :draft])
        )

      agent = Atelier.agent("conversation")
      assert Atelier.draft_holder(agent).by == "just-an-id"
    end

    test "every change-request action records its actor" do
      agent = Atelier.agent("conversation")
      {:ok, _draft} = Atelier.open_draft(agent, @ryan)
      agent = Atelier.agent("conversation")

      {:ok, cr} = Atelier.propose(agent, @ryan, %{title: "Terser"})

      assert Atelier.actor_label(cr.author_id) == "ryan@example.com"

      sam = Atelier.actor("uuid-2", name: "sam@example.com", permissions: [:view, :approve])
      {:ok, _} = Atelier.approve(cr, sam)

      assert Atelier.actor_label("uuid-2") == "sam@example.com"
    end
  end

  describe "best effort, never load-bearing" do
    test "a label that cannot be written does not stop the action" do
      original = Application.get_env(:atelier, :repo)
      on_exit(fn -> Application.put_env(:atelier, :repo, original) end)

      # Remembering is a display nicety; it must not be able to break what it
      # was decorating.
      Application.put_env(:atelier, :repo, Atelier.NoSuchRepo)

      assert Atelier.remember_actor(@ryan) == :ok
      assert Atelier.actor_label(@ryan.id) == @ryan.id
    end
  end
end

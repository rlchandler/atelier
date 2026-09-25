defmodule HelloAgent.Repo.Migrations.ImportStory do
  @moduledoc """
  A two-step chain and the agents it runs, imported once.

  Agents first, then the chain: a step pins an agent version, and there is
  nothing to pin to otherwise. The second step is gated, so a run parks after
  the outline until somebody approves it — which is what the story page shows.
  """

  use Ecto.Migration

  alias Atelier.Migration
  alias Atelier.Migration.ChainBuilder

  @chain_key "story"
  @agent_keys ["story:outline", "story:draft"]

  def up do
    Migration.import_definitions([
      %{
        agent_key: "story:outline",
        name: "Story outline",
        description: "Turns a topic into three beats.",
        system_prompt: """
        You plan very short stories. You are given a topic. Answer with exactly
        three numbered beats, one line each, that a story on that topic could
        follow. No title, no preamble, nothing after the third beat.
        """,
        model: %{"provider" => "grok", "model" => "grok-3"}
      },
      %{
        agent_key: "story:draft",
        name: "Story draft",
        description: "Writes the story the outline describes.",
        system_prompt: """
        You write very short stories. You are given a topic and a three-beat
        outline. Write the story in one paragraph of at most 120 words, following
        the beats in order. Answer with the story only.
        """,
        model: %{"provider" => "grok", "model" => "grok-3"}
      }
    ])

    story =
      ChainBuilder.new()
      |> ChainBuilder.key(@chain_key)
      |> ChainBuilder.name("Story")
      |> ChainBuilder.description("A topic in, an outline, then — once approved — a story.")
      |> ChainBuilder.add_step(name: "Outline", agent_key: "story:outline")
      |> ChainBuilder.add_step(name: "Write", agent_key: "story:draft", gate: :approval)
      |> ChainBuilder.build()

    Migration.import_chains([story])
  end

  def down do
    Migration.remove_chains([@chain_key])
    Migration.remove_definitions(@agent_keys)
  end
end

defmodule HelloAgent.Repo.Migrations.ImportStory do
  @moduledoc """
  A two-node composition and the agents it runs, imported once.

  Agents first, then the composition: creating a version pins each node to the
  agent version live at that moment, and there is nothing to pin to otherwise.
  The second node is gated, so a run parks after the outline until somebody
  approves it — which is what the story page shows.
  """

  use Ecto.Migration

  alias Atelier.Migration

  @composition_key "story"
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

    # Authored as a chain — a list of steps — and normalised by the chain
    # pattern into the nodes and edges the engine runs. The author never names
    # a node id or an edge; a chain is a line and the order implies it.
    Migration.import_compositions([
      %{
        key: @composition_key,
        name: "Story",
        description: "A topic in, an outline, then — once approved — a story.",
        pattern: "chain",
        authored: [
          %{"label" => "Outline", "agent_key" => "story:outline"},
          %{"label" => "Write", "agent_key" => "story:draft", "gate" => "approval"}
        ]
      }
    ])
  end

  def down do
    Migration.remove_compositions([@composition_key])
    Migration.remove_definitions(@agent_keys)
  end
end

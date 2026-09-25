defmodule HelloAgent.Repo.Migrations.ImportHello do
  @moduledoc """
  The agent and its tool's contract, imported once.

  A migration rather than a seed script so every database starts identical.
  After this the database is the only copy: edits happen at the builder's
  screens, go through a change request, and publish without a deploy.

  Every value is a literal on purpose. A prompt fetched from a module would
  give a different answer once somebody edited that module, and a setup months
  later would build a different database from the same commit.
  """

  use Ecto.Migration

  @agent_key "hello"

  def up do
    Atelier.Migration.import_tools([
      %{
        name: "clock",
        description:
          "The current time, in UTC. Call it when the greeting should mention the time.",
        input_schema: %{"type" => "object", "properties" => %{}},
        output: %{"type" => "string", "description" => "The current UTC time, ISO 8601."},
        side_effect_free: true
      }
    ])

    Atelier.Migration.import_definitions([
      %{
        agent_key: @agent_key,
        name: "Hello",
        description: "Greets whoever is named, and tells them the time.",
        system_prompt: """
        You are a cheerful greeter. The person you are talking to is called {{name}}.
        Greet them by name in one short sentence, then tell them the current time,
        which you get by calling the clock tool. Do not guess the time.
        """,
        context_variables: [%{name: "name", required: true, description: "Who to greet."}],
        tools: ["clock"],
        model: %{"provider" => "grok", "model" => "grok-3"}
      }
    ])
  end

  def down do
    Atelier.Migration.remove_definitions([@agent_key])
    Atelier.Migration.remove_tools(["clock"])
  end
end

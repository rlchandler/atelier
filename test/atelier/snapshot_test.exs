defmodule Atelier.SnapshotTest do
  @moduledoc """
  Taking part of a database rather than all of it.

  "Send me your triage agent" and "restore everything" are the same operation at
  different sizes, so what is defended here is that the small size is real: a
  one-agent bundle carries that agent and what it needs to be publishable where
  it lands, and a one-chain bundle carries a chain that can actually run.
  """

  use Atelier.DataCase, async: false

  setup do
    Atelier.Seed.seed()
    :ok
  end

  defp decode(bundle) do
    {:ok, decoded} = Atelier.decode_export(bundle)
    decoded
  end

  defp agent_keys(decoded), do: Enum.map(decoded["agents"] || [], & &1["definition"]["agent_key"])

  defp sections(decoded) do
    for {k, v} <- decoded, is_list(v), v != [], do: k
  end

  describe "one agent" do
    test "travels alone, with the contracts it names" do
      key = Atelier.Seed.conversation_key()

      decoded = decode(Atelier.export_bundle(agent: key))

      assert agent_keys(decoded) == [key]
      refute Map.has_key?(decoded, "chains")

      # A definition names its middleware as strings, resolved through the host's
      # registry at publish time. One whose contracts stayed behind imports fine
      # and then cannot be published, which is a worse place to find out.
      names = Enum.map(decoded["middleware"], & &1["name"])
      assert "ConversationTitle" in names
      assert "Summarization" in names

      # And not the whole catalogue.
      assert length(names) == 2
    end

    test "resolves the older middleware shape rather than dropping it" do
      # A definition written before contracts existed carries
      # `%{"module" => "Sagents.Middleware.Summarization"}` while the catalogue
      # keys on `Summarization`. Reading the key out by hand matched neither, so
      # every such agent bundled with no middleware at all and could not be
      # published where it landed. This database still has rows in that shape.
      key = Atelier.Seed.conversation_key()
      agent = Atelier.agent(key)
      current = Atelier.published_definition(key)

      old_shape = %{
        current
        | middleware: [%{"module" => "Sagents.Middleware.Summarization", "locked" => false}]
      }

      version = Atelier.Test.version(agent, old_shape, status: "published")
      Atelier.Test.make_live(agent, version)
      Atelier.invalidate_all()

      names = Enum.map(decode(Atelier.export_bundle(agent: key))["middleware"], & &1["name"])

      assert names == ["Summarization"]
    end

    test "carries its own cases and nobody else's" do
      key = Atelier.Seed.onboarding_key("user_base_analysis")

      decoded = decode(Atelier.export_bundle(agent: key))

      assert Enum.all?(decoded["cases"], &(&1["agent_key"] == key))
      assert decoded["cases"] != []
    end

    test "a key nothing matches writes an empty bundle rather than everything" do
      # The failure mode of a typo is a file that is quietly about nothing, not
      # a file that is quietly about everything.
      decoded = decode(Atelier.export_bundle(agent: "not-an-agent"))

      assert sections(decoded) == []
    end

    test "several at once" do
      keys = [Atelier.Seed.conversation_key(), "dashboard_chat"]

      assert Enum.sort(agent_keys(decode(Atelier.export_bundle(agent: keys)))) == Enum.sort(keys)
    end
  end

  describe "one chain" do
    test "brings the agents its steps name" do
      decoded = decode(Atelier.export_bundle(chain: "infra_build"))

      step_keys = Enum.map(hd(decoded["chains"])["steps"], & &1["agent_key"])

      # A chain that arrived without them would land as steps pointing at
      # nothing, which imports cleanly and fails on the first run.
      assert Enum.sort(agent_keys(decoded)) == Enum.sort(step_keys)
      assert hd(decoded["chains"])["key"] == "infra_build"
    end

    test "is self-contained enough to rebuild the chain in an empty database" do
      taken = Atelier.export_bundle(chain: "infra_build")

      empty_atelier!()

      {:ok, result} = Atelier.import_bundle(taken)

      assert "infra_build" in result.written
      version = Atelier.chain_version("infra_build")

      # Every step resolves to a definition, which is the whole claim.
      for step <- version.steps do
        assert {:ok, definition} = Atelier.chain_step("infra_build", step["agent_key"])
        assert definition.system_prompt != ""
      end

      gates = Map.new(version.steps, &{&1["name"], &1["gate"]})
      assert gates["Run Plan"] == "approval"
    end

    test "carries the version each step pinned, not whatever is live now" do
      key = "infra_build:run-plan"
      agent = Atelier.agent(key)
      original = Atelier.published_definition(key)

      # The chain stays pinned to v1 while the agent moves on. A bundle that
      # picked up the live prompt would not be the chain that was running.
      v2 =
        Atelier.Test.version(agent, %{original | system_prompt: "Rewritten."},
          status: "published"
        )

      Atelier.Test.make_live(agent, v2)
      Atelier.invalidate_all()

      assert Atelier.published_definition(key).system_prompt == "Rewritten."

      decoded = decode(Atelier.export_bundle(chain: "infra_build"))
      carried = Enum.find(decoded["agents"], &(&1["definition"]["agent_key"] == key))

      assert carried["definition"]["system_prompt"] == original.system_prompt
    end

    test "rewrites the pins to the version the bundle actually carries" do
      key = "infra_build:run-plan"
      agent = Atelier.agent(key)
      original = Atelier.published_definition(key)

      v2 = Atelier.Test.version(agent, %{original | system_prompt: "v2."}, status: "published")
      Atelier.Test.make_live(agent, v2)

      chain = Atelier.chain("infra_build")

      steps =
        Enum.map(Atelier.chain_version("infra_build").steps, fn step ->
          if step["agent_key"] == key, do: Map.put(step, "agent_version", 2), else: step
        end)

      {:ok, republished} = Atelier.create_chain_version(chain, steps, status: "published")
      {:ok, _} = Atelier.activate_chain_version(chain, republished)
      Atelier.invalidate_all()

      taken = Atelier.export_bundle(chain: "infra_build")

      # A bundle carries one version of each agent and an import writes it as
      # version 1. A step still saying "2" would land pointing at a version the
      # target does not have.
      carried_step =
        taken
        |> decode()
        |> Map.fetch!("chains")
        |> hd()
        |> Map.fetch!("steps")
        |> Enum.find(&(&1["agent_key"] == key))

      assert carried_step["agent_version"] == 1

      empty_atelier!()
      {:ok, _} = Atelier.import_bundle(taken)

      # And the content that arrives under version 1 is what step 4 was running.
      assert {:ok, resolved} = Atelier.chain_step("infra_build", key)
      assert resolved.system_prompt == "v2."
    end

    test "--no-agents takes the arrangement alone" do
      decoded = decode(Atelier.export_bundle(chain: "infra_build", agents: false))

      assert sections(decoded) == ["chains"] or "agents" not in sections(decoded)
      refute Map.has_key?(decoded, "agents")
      assert length(hd(decoded["chains"])["steps"]) == 5
    end
  end

  describe "sections" do
    test "naming one as false takes everything else" do
      # Not "only the true ones", which for `--no-cases` alone would be nothing.
      decoded = decode(Atelier.export_bundle(cases: false))

      assert "agents" in sections(decoded)
      assert "chains" in sections(decoded)
      refute Map.has_key?(decoded, "cases")
    end

    test "naming one as true still takes only that one" do
      decoded = decode(Atelier.export_bundle(agents: true))

      assert sections(decoded) == ["agents"]
    end
  end

  defp empty_atelier! do
    for table <- ~w(atelier_test_cases atelier_fixtures atelier_agent_versions atelier_agents
                    atelier_chain_versions atelier_chains) do
      Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM #{table}", [])
    end

    Atelier.invalidate_all()
  end
end

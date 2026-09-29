defmodule Atelier.SnapshotTest do
  @moduledoc """
  Taking part of a database rather than all of it.

  "Send me your triage agent" and "restore everything" are the same operation at
  different sizes, so what is defended here is that the small size is real: a
  one-agent bundle carries that agent and what it needs to be publishable where
  it lands, and a one-composition bundle carries a composition that can actually run.
  """

  use Atelier.Test.DataCase, async: false

  setup do
    Atelier.Test.Seed.seed()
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
      key = Atelier.Test.Seed.conversation_key()

      decoded = decode(Atelier.export_bundle(agent: key))

      assert agent_keys(decoded) == [key]
      refute Map.has_key?(decoded, "compositions")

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
      key = Atelier.Test.Seed.conversation_key()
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
      key = Atelier.Test.Seed.onboarding_key("user_base_analysis")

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
      keys = [Atelier.Test.Seed.conversation_key(), "dashboard_chat"]

      assert Enum.sort(agent_keys(decode(Atelier.export_bundle(agent: keys)))) == Enum.sort(keys)
    end
  end

  describe "sections" do
    test "naming one as false takes everything else" do
      # Not "only the true ones", which for `--no-cases` alone would be nothing.
      decoded = decode(Atelier.export_bundle(cases: false))

      assert "agents" in sections(decoded)
      assert "compositions" in sections(decoded)
      refute Map.has_key?(decoded, "cases")
    end

    test "naming one as true still takes only that one" do
      decoded = decode(Atelier.export_bundle(agents: true))

      assert sections(decoded) == ["agents"]
    end
  end

  defp empty_atelier! do
    for table <- ~w(atelier_test_cases atelier_fixtures atelier_agent_versions atelier_agents
                    atelier_composition_versions atelier_compositions) do
      Ecto.Adapters.SQL.query!(Atelier.TestRepo, "DELETE FROM #{table}", [])
    end

    Atelier.invalidate_all()
  end
end

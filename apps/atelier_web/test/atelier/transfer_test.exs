defmodule Atelier.TransferTest do
  @moduledoc """
  Moving definitions between environments.

  Transfer is unrestricted in direction — laptop to prod, prod to laptop — and
  authenticated by a key with no user attached. That is safe for exactly one
  reason: a transfer can only ever create a **draft**. The gate is not the wire,
  it is the publish. Most of what follows defends that sentence.
  """

  use Atelier.ConnCase, async: false

  @key "test-transfer-key"

  setup do
    previous = Application.get_env(:atelier, :transfer_key)

    on_exit(fn ->
      Application.put_env(:atelier, :transfer_key, previous)
      Application.delete_env(:atelier, :environment_label)
      Application.delete_env(:atelier, :transfer_read_only)
    end)

    Application.put_env(:atelier, :transfer_key, @key)
    Application.put_env(:atelier, :environment_label, "test-env")

    Atelier.Test.Seed.seed()
    :ok
  end

  defp signed(conn), do: put_req_header(conn, "authorization", "Bearer " <> @key)

  describe "the endpoint fails closed" do
    test "404s entirely when no key is configured", %{conn: conn} do
      Application.delete_env(:atelier, :transfer_key)

      # An environment nobody deliberately opened is not quietly open.
      assert conn |> signed() |> get("/api/atelier/agents") |> response(404)
    end

    test "rejects a wrong key", %{conn: conn} do
      conn = put_req_header(conn, "authorization", "Bearer nope")

      assert conn |> get("/api/atelier/agents") |> json_response(401)
    end

    test "rejects no key at all", %{conn: conn} do
      assert conn |> get("/api/atelier/agents") |> json_response(401)
    end
  end

  describe "list and describe" do
    test "describe says what we speak", %{conn: conn} do
      body = conn |> signed() |> get("/api/atelier/describe") |> json_response(200)

      assert body["format_version"] == Atelier.definition_format_version()
      assert body["label"] == "test-env"
      assert "receive" in body["accepts"]
    end

    test "list reports every agent with its live version and hash", %{conn: conn} do
      body = conn |> signed() |> get("/api/atelier/agents") |> json_response(200)

      keys = Enum.map(body["agents"], & &1["agent_key"])
      assert "conversation" in keys

      entry = Enum.find(body["agents"], &(&1["agent_key"] == "conversation"))
      assert entry["version"] == 1
      assert entry["content_hash"]
    end
  end

  describe "fetch" do
    test "serves the live definition in an envelope that verifies", %{conn: conn} do
      body =
        conn |> signed() |> get("/api/atelier/agents/conversation") |> json_response(200)

      assert {:ok, definition, provenance} = Atelier.open_envelope(body)
      assert definition.agent_key == "conversation"
      assert definition.system_prompt =~ "DevOps AI assistant"
      assert provenance.environment == "test-env"
    end

    test "serves a named published version, so you can pull what staging is testing", %{
      conn: conn
    } do
      agent = Atelier.agent("conversation")
      live = Atelier.published_definition("conversation")

      _v2 =
        Atelier.Test.version(agent, %{live | system_prompt: "v2"}, status: "published")

      body =
        conn
        |> signed()
        |> get("/api/atelier/agents/conversation", version: "2")
        |> json_response(200)

      assert {:ok, definition, _} = Atelier.open_envelope(body)
      assert definition.system_prompt == "v2"
    end

    test "never serves a draft, and reports it as absent rather than forbidden", %{conn: conn} do
      agent = Atelier.agent("conversation")
      live = Atelier.published_definition("conversation")

      _draft =
        Atelier.Test.version(agent, %{live | system_prompt: "wip"}, status: "draft")

      # Whether somebody is midway through writing something is itself
      # information a peer has no business learning.
      assert conn
             |> signed()
             |> get("/api/atelier/agents/conversation", version: "2")
             |> json_response(404)
    end
  end

  describe "an envelope" do
    test "carries a hash, and a payload that disagrees with it is refused" do
      definition = Atelier.published_definition("conversation")
      envelope = Atelier.envelope(definition, version: 1, environment: "somewhere")

      tampered = put_in(envelope, ["definition", "system_prompt"], "something else entirely")

      assert {:error, :hash_mismatch} = Atelier.open_envelope(tampered)
    end

    test "is refused outright when malformed" do
      assert {:error, :malformed_envelope} = Atelier.open_envelope(%{"nope" => true})
    end
  end

  describe "receiving" do
    setup do
      definition = Atelier.published_definition("conversation")

      envelope =
        Atelier.envelope(%{definition | system_prompt: "From elsewhere."},
          version: 9,
          environment: "staging"
        )

      %{envelope: envelope}
    end

    test "lands as a draft, never live", %{conn: conn, envelope: envelope} do
      body =
        conn
        |> signed()
        |> post("/api/atelier/agents/conversation", envelope)
        |> json_response(200)

      assert body["landed"]
      assert body["status"] == "draft"

      # The live version is untouched. Going live requires a change request here.
      live = Atelier.published_definition("conversation")
      assert live.system_prompt =~ "DevOps AI assistant"
    end

    test "records where it came from", %{conn: conn, envelope: envelope} do
      conn |> signed() |> post("/api/atelier/agents/conversation", envelope)

      agent = Atelier.agent("conversation")
      draft = Atelier.draft(agent)

      assert draft.origin == "transferred"
      assert draft.source_environment == "staging"
      assert draft.source_version == 9
      assert draft.transferred_at
    end

    test "never clobbers work in progress — it lands alongside it", %{
      conn: conn,
      envelope: envelope
    } do
      agent = Atelier.agent("conversation")

      {:ok, mine} =
        Atelier.open_draft(
          agent,
          Atelier.actor("ryan", permissions: [:view, :draft])
        )

      body =
        conn
        |> signed()
        |> post("/api/atelier/agents/conversation", envelope)
        |> json_response(200)

      assert body["alongside_existing"]
      assert body["status"] == "proposed"

      # My draft is still mine.
      agent = Atelier.agent("conversation")
      assert Atelier.draft(agent).id == mine.id
    end

    test "reports what would stop it running here, without refusing it", %{conn: conn} do
      definition = Atelier.published_definition("conversation")

      envelope =
        Atelier.envelope(%{definition | tools: ["a_tool_nobody_implemented"]},
          version: 4,
          environment: "staging"
        )

      body =
        conn
        |> signed()
        |> post("/api/atelier/agents/conversation", envelope)
        |> json_response(200)

      # An unrunnable draft is a reasonable thing to receive and an unpublishable
      # one; the publish gate already knows the difference.
      assert body["landed"]
      kinds = Enum.map(body["findings"], & &1["kind"])
      assert "unimplemented_tools" in kinds
    end

    test "refuses when this environment does not accept transfers", %{
      conn: conn,
      envelope: envelope
    } do
      Application.put_env(:atelier, :transfer_read_only, true)

      assert conn
             |> signed()
             |> post("/api/atelier/agents/conversation", envelope)
             |> json_response(403)
    end

    test "there is no way to publish over the wire", %{conn: conn, envelope: envelope} do
      conn |> signed() |> post("/api/atelier/agents/conversation", envelope)

      # The whole API is describe, list, fetch, receive. Nothing activates, and
      # the landed version is not published.
      agent = Atelier.agent("conversation")
      landed = Atelier.draft(agent)

      assert landed.status == "draft"
      assert agent.active_version_id != landed.id
      assert Atelier.activations(agent.id) == []
    end
  end

  describe "validation on receipt" do
    test "flags a provider this environment has no key for" do
      definition = Atelier.published_definition("conversation")
      elsewhere = %{definition | model: %{"provider" => "some_provider_we_lack", "model" => "x"}}

      kinds = Enum.map(Atelier.envelope_findings(elsewhere), & &1.kind)

      assert :provider_unavailable in kinds
    end

    test "flags the receiving environment's own missing key, not the sender's" do
      # The test environment has no provider keys, so every definition arrives
      # unrunnable here — which is exactly the finding worth surfacing, and the
      # reason validation happens on receipt rather than on send.
      definition = Atelier.published_definition("conversation")

      assert [%{kind: :provider_unavailable, detail: detail}] =
               Atelier.envelope_findings(definition)

      assert detail =~ "grok"
    end

    test "passes once the provider is configured here" do
      # The suite's provider table reads grok's key from this variable.
      on_exit(fn -> System.delete_env("ATELIER_TEST_GROK_KEY") end)
      System.put_env("ATELIER_TEST_GROK_KEY", "test-key")

      definition = Atelier.published_definition("conversation")

      assert Atelier.envelope_findings(definition) == []
    end
  end

  describe "landing an unknown agent" do
    test "creates it as an authored agent, with the transfer as its first draft" do
      definition = Atelier.published_definition("conversation")

      {:ok, %{version: version}} =
        Atelier.land_envelope(%{definition | agent_key: "not_here"}, %{})

      # The strongest thing a transfer can do is still create a draft: nothing
      # is live, and the first publish goes through a change request here.
      agent = Atelier.agent("not_here")
      assert agent.origin == "authored"
      assert is_nil(agent.active_version_id)
      assert agent.draft_version_id == version.id
      assert version.origin == "transferred" and version.status == "draft"
    end

    test "still refuses a key a host could not ask for" do
      definition = Atelier.published_definition("conversation")

      assert {:error, {:unknown_agent, "Not Here"}} =
               Atelier.land_envelope(%{definition | agent_key: "Not Here"}, %{})
    end
  end

  describe "the registry" do
    test "refuses to store a key with no encryption secret configured" do
      previous = Application.get_env(:atelier, :secret_key)
      on_exit(fn -> Application.put_env(:atelier, :secret_key, previous) end)
      Application.delete_env(:atelier, :secret_key)

      # A credential quietly written unencrypted is worse than one that failed
      # loudly to save.
      assert {:error, :no_encryption_secret} =
               Atelier.register_environment(%{
                 name: "prod",
                 base_url: "https://x.example",
                 api_key: "k"
               })
    end

    test "round-trips a key through encryption without storing it plainly" do
      Application.put_env(:atelier, :secret_key, String.duplicate("s", 32))

      {:ok, environment} =
        Atelier.register_environment(%{
          name: "prod",
          base_url: "https://x.example",
          api_key: "secret-key"
        })

      assert Atelier.environment_api_key(environment) == "secret-key"
      refute environment.api_key_encrypted == "secret-key"
      refute to_string(environment.api_key_encrypted) =~ "secret-key"
    end

    test "rejects a base URL that is not one" do
      assert {:error, changeset} =
               Atelier.register_environment(%{name: "x", base_url: "prod.example"})

      assert "must start with http:// or https://" in errors_on(changeset).base_url
    end
  end
end

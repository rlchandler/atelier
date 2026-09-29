defmodule Atelier.Traces.RedactorTest do
  use ExUnit.Case, async: false

  alias Atelier.Traces.Redactor

  setup do
    on_exit(&Atelier.Observability.reset_overrides/0)
    Atelier.Observability.reset_overrides()
    :ok
  end

  test "marks secret-keyed values and keeps the shape" do
    Atelier.Observability.put_local(:redact, true)

    payload = %{
      "api_key" => "sk-1",
      "messages" => [%{"Authorization" => "Bearer x", "content" => "hi"}]
    }

    assert Redactor.redact(payload) == %{
             "api_key" => "__redacted__",
             "messages" => [%{"Authorization" => "__redacted__", "content" => "hi"}]
           }
  end

  test "is a no-op when the switch is off, and force/1 ignores the switch" do
    Atelier.Observability.put_local(:redact, false)

    assert Redactor.redact(%{"token" => "t"}) == %{"token" => "t"}
    assert Redactor.force(%{"token" => "t"}) == %{"token" => "__redacted__"}
  end

  test "the four spellings that got through before" do
    # Each of these is a secret under a name the exact list happened not to
    # hold: a request header, an OAuth body, a session, a provider config.
    Atelier.Observability.put_local(:redact, true)

    payload = %{
      "x-api-key" => "sk-1",
      "client_secret" => "cs-1",
      "cookie" => "session=abc",
      "openai_api_key" => "sk-2",
      "OPENAI_API_KEY" => "sk-3"
    }

    assert Redactor.redact(payload) == %{
             "x-api-key" => "__redacted__",
             "client_secret" => "__redacted__",
             "cookie" => "__redacted__",
             "openai_api_key" => "__redacted__",
             "OPENAI_API_KEY" => "__redacted__"
           }
  end

  test "it leaves the keys replay needs alone" do
    # Redacting these would be worse than missing a secret: capture exists so a
    # request can be replayed, and a replay needs the request it captured.
    Atelier.Observability.put_local(:redact, true)

    payload = %{
      "idempotency_key" => "req-1",
      "partition_key" => "p-1",
      "cache_key" => "c-1",
      "client_id" => "app-1",
      "max_tokens" => 512,
      "prompt_tokens" => 12,
      "stop" => ["\n"]
    }

    assert Redactor.redact(payload) == payload
  end
end

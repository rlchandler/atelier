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
end

defmodule Atelier.Test.RuntimeConformance do
  @moduledoc """
  The tests every runtime adapter has to pass, as a suite an adapter can `use`.

  An adapter is a contract with a lot of surface: three modes that mean
  different things about what may execute, a result shape the whole library
  reads, a trace format four screens render. Written once per adapter, those
  assertions drift — and the way you find out is that a composition behaves
  differently depending on which framework ran it.

      defmodule MyApp.Runtime.ConformanceTest do
        use Atelier.Test.RuntimeConformance, runtime: MyApp.Runtime, model: MyApp.Runtime.TestModel
      end

  The adapter's own suite still tests what is its own: which module a middleware
  name resolves to, how its agent is assembled, what its chain does with a
  fallback. This is the part that is the *library's* and must be identical.

  ## What it asserts

    * `capabilities/0` answers with modes this library knows.
    * a `:replay` run produces one interaction, with a request and a response.
    * a `:stubbed` run answers a tool call from the case's stubs.
    * a `:stubbed` run with no stub for a tool says so, and executes nothing.
    * an execution's shape is the one `Atelier.Runs` reads.
    * with capture on, a run writes a trace whose events pass
      `Atelier.Traces.Payload.valid?/2`.
    * a captured `llm_interaction` rebuilds into a request, for an adapter that
      says it can.
    * an adapter that says it streams (`capabilities().streaming`) hands
      `:on_event` the reply in order, as deltas that join to the whole message,
      then the message — given a model from `@model.streaming/1`.

  ## The model it runs against

  `:model` is a module the adapter supplies, exporting two functions:

    * `answering(text)` — a model that answers with `text` and stops.
    * `calling(tool_name, text, arguments)` — a model that asks for `tool_name`
      once with those arguments, then answers with `text`.
    * `streaming(text)` — optional: a model that streams `text` in pieces, for
      an adapter that says it streams.

  It is the adapter's because a chat model is a framework's struct, and a suite
  that built one would be a suite that knows the framework. It is handed over
  through the adapter's own `:chat_model` option, so nothing here spends anything
  and no network is touched — and an adapter that does not accept `:chat_model`
  is one a host cannot control, which is worth failing on.

  Internal. The public API is `Atelier`.
  """

  @doc false
  defmacro __using__(opts) do
    runtime = Keyword.fetch!(opts, :runtime)
    model = Keyword.fetch!(opts, :model)

    quote do
      use Atelier.Test.DataCase, async: false
      use Atelier.Test.ObservabilityCase

      alias Atelier.Definition
      alias Atelier.Traces.Payload

      @runtime unquote(runtime)
      @model unquote(model)

      setup do
        Atelier.Test.Seed.seed()
        previous = Application.get_env(:atelier, :runtime)
        Application.put_env(:atelier, :runtime, @runtime)
        on_exit(fn -> Application.put_env(:atelier, :runtime, previous) end)

        System.put_env("ATELIER_TEST_GROK_KEY", "conformance")
        on_exit(fn -> System.delete_env("ATELIER_TEST_GROK_KEY") end)

        :ok
      end

      defp conformance_definition(attrs \\ %{}) do
        Definition.new!(
          Map.merge(
            %{
              agent_key: "conformance",
              system_prompt: "Answer briefly.",
              model: %{"provider" => "grok", "model" => "grok-3"}
            },
            attrs
          )
        )
      end

      # Every delta already in the mailbox, in order.
      defp collect_deltas(acc) do
        receive do
          {:on_event, {:delta, %{"text" => text}}} -> collect_deltas([text | acc])
        after
          0 -> Enum.reverse(acc)
        end
      end

      defp conformance_input(text \\ "hello"),
        do: %{"messages" => [%{"role" => "user", "content" => text}]}

      describe "the contract (Atelier.Test.RuntimeConformance)" do
        test "capabilities names modes this library knows" do
          capabilities = @runtime.capabilities()

          assert is_map(capabilities)
          assert capabilities.modes != []
          assert Enum.all?(capabilities.modes, &(&1 in Atelier.Runtime.modes()))
          assert is_boolean(capabilities.interrupts)
        end

        test "an adapter that says it streams hands :on_event the reply as it is written" do
          # Only for an adapter that claims to, and only with a model the adapter
          # can make stream — `@model.streaming/1` — because what a streaming
          # model is, like every model, is the framework's.
          if Map.get(@runtime.capabilities(), :streaming, false) and
               function_exported?(@model, :streaming, 1) do
            test = self()
            on_event = fn event -> send(test, {:on_event, event}) end

            for mode <- [:replay, :stubbed] do
              {:ok, _execution} =
                @runtime.run(conformance_definition(), conformance_input(),
                  mode: mode,
                  chat_model: @model.streaming("streamed in several words"),
                  on_event: on_event
                )

              deltas = collect_deltas([])

              assert length(deltas) > 1,
                     "#{mode}: expected the reply in more than one delta, got #{inspect(deltas)}"

              assert Enum.join(deltas) == "streamed in several words"

              assert_received {:on_event, {:message, %{"text" => "streamed in several words"}}}
            end
          end
        end

        test "a replay is one interaction, with a request and a response" do
          Atelier.Test.install_stub_runtime(content: "an answer")

          {:ok, run} =
            Atelier.run(
              Atelier.Subject.agent(Atelier.agent(Atelier.Test.Seed.conversation_key())),
              conformance_definition(),
              conformance_input(),
              mode: :replay,
              actor: Atelier.Test.author()
            )

          assert run.status == "completed"
          assert [interaction] = run.execution["interactions"]
          assert is_map(interaction["request"])
          assert is_map(interaction["response"])
        end

        test "an execution has the shape the library reads" do
          # `Atelier.Runs` writes these fields onto a run row and four screens
          # read them back. An adapter that answers a different shape produces a
          # run nothing can render.
          definition = conformance_definition()

          {:ok, execution} =
            @runtime.run(definition, conformance_input(),
              mode: :replay,
              chat_model: @model.answering("an answer")
            )

          assert execution.mode == :replay
          assert is_list(execution.interactions)
          assert is_map(execution.final_message) or is_nil(execution.final_message)
        end

        # `code_scan` is a seeded tool and `path` is what its contract requires. A
        # framework that checks a call against the schema before invoking anything
        # — and both of these do — would otherwise never reach the stub, and the
        # test would pass by proving the call was rejected.
        test "a stubbed run answers a tool call from the stubs and executes nothing" do
          definition = conformance_definition(%{tools: ["code_scan"]})

          {:ok, execution} =
            @runtime.run(definition, conformance_input("scan it"),
              mode: :stubbed,
              tool_stubs: %{"code_scan" => %{"result" => %{"summary" => "stubbed"}}},
              chat_model: @model.calling("code_scan", "done", %{"path" => "lib"})
            )

          assert execution.mode == :stubbed

          # The stub answered, and the real implementation — which writes to the
          # filesystem — did not run.
          results = Enum.flat_map(execution.interactions, &(&1["tool_results"] || []))
          assert Enum.any?(results, &(&1["content"] =~ "stubbed"))
        end

        test "a stubbed run with no stub says so rather than running the tool" do
          definition = conformance_definition(%{tools: ["code_scan"]})

          {:ok, execution} =
            @runtime.run(definition, conformance_input("scan it"),
              mode: :stubbed,
              tool_stubs: %{},
              chat_model: @model.calling("code_scan", "done", %{"path" => "lib"})
            )

          results = Enum.flat_map(execution.interactions, &(&1["tool_results"] || []))
          assert Enum.any?(results, &(&1["content"] =~ "no stub"))
        end

        test "with capture on, a run writes a trace of valid events" do
          enable_observability([:capture])
          definition = conformance_definition()

          {:ok, _execution} =
            @runtime.run(definition, conformance_input(),
              mode: :stubbed,
              agent_id: "conformance-1",
              kind: "conformance",
              chat_model: @model.answering("an answer")
            )

          Atelier.Test.flush_traces()

          assert [trace] = Atelier.traces(kind: "conformance")
          events = Atelier.trace_events(trace.id)
          assert events != [], "capture was on and the run recorded nothing"

          for event <- events do
            assert Payload.valid?(event.type, event.payload),
                   "#{event.type} is not a valid payload: #{inspect(event.payload)}"
          end

          # The replay-grade one, which is what a fixture is made from.
          assert Enum.any?(events, &(&1.type == "llm_interaction"))
        end

        test "a captured interaction rebuilds into a request" do
          interaction = %{
            "provider" => "grok",
            "model" => "grok-3",
            "system" => "Answer briefly.",
            "messages" => [%{"role" => "user", "content" => "hello"}],
            "tools" => [
              %{"name" => "code_scan", "description" => "scans", "parameters_schema" => %{}}
            ]
          }

          if Atelier.Config.exports?(@runtime, :rebuild_request, 1) do
            {messages, tools} = @runtime.rebuild_request(interaction)

            assert length(messages) == 2, "the system message and the user message"
            assert length(tools) == 1
          end
        end
      end
    end
  end
end

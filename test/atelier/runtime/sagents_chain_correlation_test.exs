if Code.ensure_loaded?(Sagents.Agent) do
  defmodule Atelier.Runtime.SagentsChainCorrelationTest do
    @moduledoc """
    A chain step's trace has to name the run and step it belongs to, or the run
    screen cannot gather its steps' traces. The runner threads those ids down as
    run opts (`chain_run_id`, `step_run_id`, `step_position`, `step_name`); the
    runtime is what stamps them onto the capture middleware.

    The regression these guard: a host that supplies its own capture middleware
    through `extra_middleware` — as the infra-build chain does — slipped past the
    injection, because a pre-built capture entry skips both `identify` and
    `ensure_capture`. Every chain-step trace then landed with `chain_run_id` nil
    and no way back to its run. The runtime now stamps the fields onto every
    capture entry from the run's own opts, so a host cannot omit them.
    """

    use ExUnit.Case, async: true

    alias Atelier.Definition
    alias Atelier.Runtime.Sagents.Observability
    alias Atelier.Runtime.Sagents

    setup do
      Atelier.Observability.put_local(:capture, true)
      on_exit(&Atelier.Observability.reset_overrides/0)
      :ok
    end

    defp definition do
      Definition.new!(%{
        agent_key: "test-agent",
        system_prompt: "hi",
        model: %{"provider" => "grok", "model" => "grok-3"}
      })
    end

    # A model `build/2` stores but never calls, so assembling the middleware
    # needs no provider config and no key.
    defp dummy_model,
      do: LangChain.ChatModels.ChatOpenAI.new!(%{model: "gpt-4o", api_key: "x"})

    defp capture_config(agent) do
      Enum.find_value(agent.middleware, fn
        %{module: Observability, config: config} -> config
        _ -> nil
      end)
    end

    test "stamps the chain-step ids onto a host-supplied capture middleware" do
      # The host builds its own capture entry, and does not set the chain ids —
      # exactly what `AiTeammate.Agents.InfraBuild.chain_middleware/3` does.
      [{Observability, host_config}] =
        Atelier.Observability.middleware(
          agent_id: "a",
          agent_key: "k",
          kind: "infra_build:Step",
          mode: :execute
        )

      refute Keyword.get(host_config, :chain_run_id)

      {:ok, agent} =
        Sagents.build(definition(),
          chat_model: dummy_model(),
          middleware: [],
          replace_default_middleware: true,
          extra_middleware: [{Observability, host_config}],
          chain_run_id: "chain-run-1",
          step_run_id: "step-run-1",
          step_position: 3,
          step_name: "Step",
          mode: :integration,
          agent_id: "a"
        )

      config = capture_config(agent)
      assert config.chain_run_id == "chain-run-1"
      assert config.step_run_id == "step-run-1"
      assert config.step_position == 3
      assert config.step_name == "Step"
      # The host's own fields are left as it set them.
      assert config.kind == "infra_build:Step"
    end

    test "leaves the chain-step ids nil when the run is not a chain step" do
      [{Observability, host_config}] =
        Atelier.Observability.middleware(agent_id: "a", kind: "standalone", mode: :execute)

      {:ok, agent} =
        Sagents.build(definition(),
          chat_model: dummy_model(),
          middleware: [],
          replace_default_middleware: true,
          extra_middleware: [{Observability, host_config}],
          mode: :integration,
          agent_id: "a"
        )

      config = capture_config(agent)
      # No chain opts in the run, so nothing is invented onto the trace.
      assert config.chain_run_id == nil
      assert config.step_run_id == nil
      assert config.step_position == nil
      assert config.kind == "standalone"
    end
  end
end

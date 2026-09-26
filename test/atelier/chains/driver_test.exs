defmodule Atelier.ChainDriverTest do
  @moduledoc """
  The loop between a chain's steps, and the decisions it hands back.

  A host's job worker is the real user and the host's own tests cover its
  policy. This covers the contract every host writes against:
  what each callback is asked, when, and what `drive/2` returns — including the
  two that are easy to get wrong and silent when you do, which are parking at a
  gate and reopening a run so a retry resumes rather than finding a chain that
  has given up.

  It drives a chain built here rather than the infra-build one, so a change to
  that chain's shape cannot quietly turn this into a test of something else.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Migration.ChainBuilder

  @agents [
    %{
      agent_key: "notes:draft",
      name: "Draft",
      system_prompt: "You draft release notes.",
      model: %{"provider" => "anthropic", "model" => "claude-sonnet-5"}
    },
    %{
      agent_key: "notes:review",
      name: "Review",
      system_prompt: "You review release notes.",
      model: %{"provider" => "anthropic", "model" => "claude-sonnet-5"}
    }
  ]

  setup do
    Atelier.Test.install_stub_runtime()

    Atelier.Migration.import_definitions(@agents)

    # The builder, doing the job it exists for: the chain under test is written
    # out here rather than assembled as maps.
    chain =
      ChainBuilder.new()
      |> ChainBuilder.key("notes")
      |> ChainBuilder.name("Release notes")
      |> ChainBuilder.add_step(name: "Draft", agent_key: "notes:draft")
      |> ChainBuilder.add_step(name: "Review", agent_key: "notes:review", gate: :approval)
      |> ChainBuilder.build()

    Atelier.Migration.import_chains([chain])

    :ok
  end

  # Callbacks run in the caller's process, so the process dictionary is enough
  # to record what was asked without a supervised agent in the way.
  defmodule Recorder do
    use Atelier.Chains.Driver

    @impl true
    def chain_run(%{chain_run: chain_run}), do: {:ok, chain_run}

    @impl true
    def approved?(%{host: host}), do: host.approve?

    @impl true
    def approver(_run), do: %{id: "sam"}

    @impl true
    def on_gate(%{host: host}, step) do
      say({:gated, step["name"]})
      host
    end

    @impl true
    def on_done(_run) do
      say(:done)
      :ok
    end

    @impl true
    def on_failed(%{host: host}, step, reason) do
      say({:failed, step["name"]})
      {host.on_failure, reason}
    end

    defp say(event), do: Process.put(:events, Process.get(:events, []) ++ [event])
  end

  defp events, do: Process.get(:events, [])

  defp host(opts \\ []) do
    chain = Atelier.chain("notes")

    {:ok, chain_run} =
      Atelier.start_chain(chain, %{"messages" => [%{"role" => "user", "content" => "go"}]},
        mode: :stubbed,
        trusted: true
      )

    %{
      chain_run: chain_run,
      approve?: Keyword.get(opts, :approve?, false),
      on_failure: Keyword.get(opts, :on_failure, :stop)
    }
  end

  describe "driving" do
    test "parks at the gate and says which step, without failing the run" do
      assert {:ok, :gated} = Recorder.drive(host(approve?: false))

      # A pause, not an outcome. A driver that returned an error here would have
      # every host treating a build waiting on a person as a broken one.
      assert {:gated, "Review"} in events()
      refute :done in events()
    end

    test "approves and carries on in the same pass when a person already said yes" do
      # What makes "approve" in a browser resume a parked build, rather than
      # needing a second thing to notice it was approved.
      assert {:ok, :done} = Recorder.drive(host(approve?: true))

      assert :done in events()
      refute Enum.any?(events(), &match?({:gated, _}, &1))
    end

    test "resuming a parked run picks up where it stopped" do
      host = host(approve?: false)
      assert {:ok, :gated} = Recorder.drive(host)

      ran = length(Atelier.chain_step_runs(host.chain_run))
      assert ran == 1

      assert {:ok, :done} = Recorder.drive(%{host | approve?: true})

      # It ran the rest, not the whole thing again.
      assert length(Atelier.chain_step_runs(host.chain_run)) == 2
    end

    test "a finished run is a no-op rather than a second execution" do
      host = host(approve?: true)
      assert {:ok, :done} = Recorder.drive(host)

      assert {:ok, :done} = Recorder.drive(host)
      assert length(Atelier.chain_step_runs(host.chain_run)) == 2
    end
  end

  describe "when a step fails" do
    setup do
      Atelier.Test.install_stub_runtime(
        content: fn _definition, _input, _opts -> {:error, "the provider said no"} end
      )

      :ok
    end

    test "hands the step and reason to the host, and returns an error" do
      assert {:error, _reason} = Recorder.drive(host())

      assert {:failed, "Draft"} in events()
    end

    test "{:retry, _} reopens the run, so the next drive resumes at the failed step" do
      host = host(on_failure: :retry)

      assert {:error, _} = Recorder.drive(host)

      # Left as "error", the next attempt would find a chain that has already
      # given up and the retry would do nothing at all — silently.
      refute Atelier.run(host.chain_run.id).status == "error"
    end

    test "{:stop, _} leaves it failed" do
      host = host(on_failure: :stop)

      assert {:error, _} = Recorder.drive(host)
      assert Atelier.run(host.chain_run.id).status == "error"
    end

    test "a return that is neither says so, rather than carrying on" do
      defmodule Confused do
        use Atelier.Chains.Driver

        @impl true
        def chain_run(%{chain_run: chain_run}), do: {:ok, chain_run}

        @impl true
        def on_failed(_run, _step, _reason), do: :ok
      end

      assert_raise ArgumentError, ~r/must return \{:retry, reason\}/, fn ->
        Confused.drive(host())
      end
    end
  end

  describe "the defaults" do
    defmodule Bare do
      use Atelier.Chains.Driver

      @impl true
      def chain_run(%{chain_run: chain_run}), do: {:ok, chain_run}
    end

    test "a driver implementing only chain_run/1 runs, and holds at the gate" do
      # Every other callback is optional, and the defaults are the cautious
      # reading: a gate nobody taught this about holds rather than opening.
      assert {:ok, :gated} = Bare.drive(host(approve?: true))
    end
  end

  describe "when there is no chain run to drive" do
    defmodule Broken do
      use Atelier.Chains.Driver

      @impl true
      def chain_run(_host), do: {:error, :no_chain}
    end

    test "the failure reaches on_failed rather than raising somewhere else" do
      assert {:error, :no_chain} = Broken.drive(%{})
    end
  end
end

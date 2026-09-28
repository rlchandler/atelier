defmodule Atelier.ChainsCharacterisationTest do
  @moduledoc """
  What the chain runner produces today, recorded so the engine rewrite has to
  answer for every difference.

  The rest of the chain suite asserts behaviour somebody decided on. This
  asserts behaviour nobody decided on: the exact shape of `execution`, the
  order of the step runs, what each one carries. Phase 2 replaces the runner
  with a general engine, and the changes that matter are the ones nobody meant
  to make — a key that quietly stopped being written, an attempt counted
  differently, a status that used to be set.

  Three chains, chosen to cover what a linear pattern can do: a clean run, a
  run stopped at a gate and approved, and a run whose step fails verification
  and is repaired.

  ## When one of these fails

  It is not automatically a bug. It is a difference, and it needs a decision:
  either the engine is wrong, or the record genuinely improved and the golden
  file should be updated in the same commit that changed it — never
  separately, and never without saying why in the message.

  Regenerate with `ATELIER_RECORD_GOLDEN=1 mix test test/atelier/chains/characterisation_test.exs`.
  """

  use Atelier.DataCase, async: false

  alias Atelier.Seed
  alias Atelier.Subject

  @actor Atelier.actor("ryan", permissions: [:view, :draft, :execute])
  @golden Path.expand("../../support/golden", __DIR__)

  defmodule Host do
    @behaviour Atelier.Chains.Host

    @impl true
    def step_context(_run, _step), do: %{}

    @impl true
    def build_opts(_run, _step), do: []

    @impl true
    def verify(_run, step, name) do
      case Process.get(:verify) do
        fun when is_function(fun, 2) -> fun.(step, name)
        _ -> :ok
      end
    end

    @impl true
    def on_step(_event, _run, _step, _payload), do: :ok
  end

  setup do
    Seed.seed()
    Atelier.Test.install_stub_runtime()

    previous = Application.get_env(:atelier, :chain_host)
    Application.put_env(:atelier, :chain_host, Host)
    on_exit(fn -> Application.put_env(:atelier, :chain_host, previous) end)

    chain = Atelier.chain(Seed.chain_key())
    version = Atelier.chain_version(chain.key)

    {:ok, fixture} =
      Atelier.create_fixture(Subject.chain(chain), %{
        name: "characterisation",
        input: %{
          "messages" => [%{"role" => "user", "content" => "A Phoenix app."}],
          "context" => %{"workdir" => "/tmp/characterisation", "plan_json" => "{}"}
        }
      })

    %{chain: chain, version: version, fixture: fixture}
  end

  test "a clean run", %{chain: chain, fixture: fixture} do
    {:ok, run} = Atelier.run_chain(chain, fixture, approve: true)

    compare("clean_run", shape(run))
  end

  test "a run held at a gate, then approved", %{chain: chain, version: version, fixture: fixture} do
    custom = version_with(chain, version, %{"Run Plan" => %{"gate" => "approval"}})

    {:ok, run} = Atelier.run_chain(custom, fixture)
    gated = shape(run)

    {:ok, run} = Atelier.approve_chain(Atelier.run(run.id), @actor)
    run = drive_to_end(run)

    compare("gated_run", %{"at_gate" => gated, "after_approval" => shape(run)})
  end

  test "a run repaired after a failed verification", %{chain: chain, fixture: fixture} do
    # The seeded chain already verifies "Terraform Generator" and declares a
    # repair budget, so the host failing that check once is the whole setup.
    Process.put(:verify, fn _step, _name ->
      case Process.get(:verify_calls, 0) do
        0 ->
          Process.put(:verify_calls, 1)
          {:error, "terraform validate failed"}

        _ ->
          :ok
      end
    end)

    {:ok, run} = Atelier.run_chain(chain, fixture, approve: true)

    compare("repaired_run", shape(run))
  end

  ## The recorded shape ---------------------------------------------------------

  # Everything that is not stable between runs is dropped: ids, timestamps,
  # durations, and the stub's own text. What is left is the structure — which
  # keys exist, in what order, holding what kind of thing.
  defp shape(%Atelier.Schema.Run{} = run) do
    %{
      "status" => run.status,
      "error" => run.error,
      "mode" => run.mode,
      "target_kind" => run.target_kind,
      "execution" => scrub(run.execution),
      "steps" =>
        run
        |> Atelier.chain_step_runs()
        |> Enum.map(fn step ->
          %{
            "status" => step.status,
            "label" => step.label,
            "step_position" => step.step_position,
            "seq" => step.seq,
            "mode" => step.mode,
            "target_kind" => step.target_kind,
            "has_parent" => not is_nil(step.parent_run_id),
            "request_keys" => step.request |> Map.keys() |> Enum.sort()
          }
        end)
    }
  end

  @volatile ~w(id run_id at started_at finished_at approved_at duration_ms latency_ms
               trace_id step_run_id chain_run_id agent_version_id version_id)

  defp scrub(%{} = map) do
    map
    |> Enum.reject(fn {key, _} -> key in @volatile end)
    |> Enum.map(fn {key, value} -> {key, scrub(value)} end)
    |> Map.new()
  end

  defp scrub(list) when is_list(list), do: Enum.map(list, &scrub/1)

  # A uuid becomes a marker, so its presence is recorded without its value. So
  # does any long string: a system prompt or a tool schema is the seed's
  # content, not the runner's behaviour, and recording it would mean an
  # unrelated edit to a seeded prompt breaks these files for no reason. Short
  # strings — statuses, step names, handoff modes, the words the runner itself
  # chooses — are kept exactly.
  defp scrub(value) when is_binary(value) do
    cond do
      value =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-/ -> "<id>"
      String.length(value) > 60 -> "<text:#{String.length(value)}>"
      true -> value
    end
  end

  defp scrub(value), do: value

  defp compare(name, actual) do
    path = Path.join(@golden, name <> ".json")
    encoded = Jason.encode!(actual, pretty: true) <> "\n"

    if System.get_env("ATELIER_RECORD_GOLDEN") == "1" do
      File.mkdir_p!(@golden)
      File.write!(path, encoded)
      ExUnit.configuration()
    else
      expected =
        case File.read(path) do
          {:ok, contents} ->
            Jason.decode!(contents)

          {:error, :enoent} ->
            flunk("""
            No golden file at #{Path.relative_to_cwd(path)}.

            Record it with:

                ATELIER_RECORD_GOLDEN=1 mix test test/atelier/chains/characterisation_test.exs
            """)
        end

      assert actual == expected, """
      The chain runner's record changed.

      This is a difference, not necessarily a bug. Decide which:

        * the engine is wrong, and this is the net doing its job; or
        * the record genuinely improved, and this file should be updated in the
          same commit that changed it, with the reason in the message.

      #{Path.relative_to_cwd(path)}
      """
    end
  end

  # The manual loop, which is one of the two ways a host drives a chain and the
  # one the engine must keep working.
  defp drive_to_end(run) do
    case Atelier.advance_chain(run) do
      {:advanced, next} -> drive_to_end(next)
      {:done, finished} -> finished
      {:gated, gated, _step} -> gated
      {:failed, failed, _step, _reason} -> failed
    end
  end

  defp version_with(chain, version, overrides) do
    steps =
      Enum.map(version.steps, fn step ->
        Map.merge(step, Map.get(overrides, step["name"], %{}))
      end)

    {:ok, custom} = Atelier.create_chain_version(chain, steps, status: "published")
    custom
  end
end

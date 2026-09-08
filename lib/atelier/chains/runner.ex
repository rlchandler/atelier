defmodule Atelier.Chains.Runner do
  @moduledoc """
  Runs a chain: each step's pinned definition, in order, with the hand-off,
  the gate, the verification, and the repair rule the chain declares.

  ## One runner

  This is the module production runs a chain through, and the module a chain
  test in the builder runs it through. That is the design, not a coincidence:
  a second runner that resembled the first would prove nothing about it. What
  differs between the two is the mode (stubbed tools in a test, executed ones
  in production), the fixture in place of a project, and which side supplies
  durability and the approval — the host, through `Atelier.Chains.Host`, or
  this module's own `run/3` loop.

  ## One step at a time

  `advance/2` runs the next incomplete step of a persisted chain run and
  returns. `run/3` loops over it for the builder; a host's job worker loops
  over it with its own retry and parking. A chain run interrupted at step three
  resumes at step three from either side, because the record of which steps
  are done lives on the chain run rather than in whoever was driving it.

  ## What a step is asked

  Its pinned definition's prompt, with the chain's context variables filled
  from the fixture and from `Atelier.Chains.Host.step_context/2`. Its user
  turn depends on the step's `handoff`: `accumulate` (the default) assembles
  the chain's input, every prior step's output under its name, and a task
  line; `last_message` hands over the previous step's answer alone.

  ## What a chain run records

  A chain-level `Atelier.Schema.Run` with a chain subject, opened before the
  first step and closed once per step — the one sanctioned exception to
  append-only — plus one ordinary run per step attempt, hung off it by
  `parent_run_id` and labelled by position. The chain run's `response` is the
  last step's answer and its `execution["interactions"]` is every step's, so
  every assertion that reads a run reads a chain run unchanged.

  Internal. The public API is `Atelier`.
  """

  alias Atelier.Chains
  alias Atelier.Chains.Host
  alias Atelier.Config
  alias Atelier.Runs
  alias Atelier.Schema.Chain
  alias Atelier.Schema.ChainVersion
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Subject

  @default_repair_max 1

  @type outcome ::
          {:advanced, Run.t()}
          | {:gated, Run.t(), map()}
          | {:done, Run.t()}
          | {:failed, Run.t(), map(), String.t()}

  @doc """
  Open a chain run without running anything.

  `chain_or_version` is a chain (its live version runs) or one version.
  Options: `:mode`, `:tool_stubs`, `:target`, `:actor`, `:label`, and
  `:trusted` for a host's own production run.
  """
  @spec start(Chain.t() | ChainVersion.t(), Fixture.t() | map(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def start(chain_or_version, fixture_or_input, opts \\ []) do
    with {:ok, version} <- version_of(chain_or_version) do
      {fixture_id, input} = resolve_input(fixture_or_input)
      subject = Subject.chain(version.chain_id)
      mode = Keyword.get(opts, :mode, :replay)

      subject
      |> Subject.columns()
      |> Map.merge(Runs.target_attrs(target_opts(opts, version)))
      |> Map.merge(%{
        version_id: version.id,
        definition_hash: version.content_hash,
        fixture_id: fixture_id,
        seq: Runs.next_seq(subject),
        label: Keyword.get(opts, :label) || "chain v#{version.version}",
        mode: to_string(mode),
        status: "running",
        request: %{"input" => input, "steps" => Enum.map(version.steps, & &1["name"])},
        execution: %{
          "mode" => to_string(mode),
          "steps" => [],
          "interactions" => [],
          "approved" => false,
          "tool_stubs" => Keyword.get(opts, :tool_stubs, %{}),
          "actor" => actor_id(opts),
          # A host's production run: no builder refusal applies, and the host's
          # runtime may spend. Never set from the builder.
          "trusted" => Keyword.get(opts, :trusted, false) == true
        }
      })
      |> Runs.insert()
    end
  end

  @doc """
  Run the next incomplete step.

  Returns what happened: `{:advanced, run}` with one more step recorded,
  `{:gated, run, step}` when the next step needs an approval the run does
  not carry, `{:done, run}` when there was nothing left, or
  `{:failed, run, step, reason}`. Calling it on a finished run says so
  rather than running anything.
  """
  @spec advance(Run.t(), keyword()) :: outcome()
  def advance(%Run{} = chain_run, opts \\ []) do
    chain_run = Runs.get(chain_run.id) || chain_run

    case {chain_run.status, next_step(chain_run)} do
      {"completed", _} ->
        {:done, chain_run}

      {"error", _} ->
        {:failed, chain_run, %{}, chain_run.error || "failed"}

      {_, nil} ->
        {:done, complete(chain_run)}

      {_, step} ->
        if gated?(chain_run, step) do
          {:gated, close(chain_run, %{status: "gated"}), step}
        else
          run_step(close_if(chain_run, "gated", %{status: "running"}), step, opts)
        end
    end
  end

  @doc """
  Record that a person approved the chain past its gate.

  The approval is on the run, not on the step: a chain with two gates would
  need two approvals, and each one names who gave it.
  """
  @spec approve(Run.t(), term()) :: {:ok, Run.t()} | {:error, term()}
  def approve(%Run{} = chain_run, actor) do
    execution =
      chain_run.execution
      |> Map.put("approved", true)
      |> Map.put("approved_by", actor_id(actor: actor))
      |> Map.put("approved_at", DateTime.to_iso8601(DateTime.utc_now()))

    {:ok, close(chain_run, %{execution: execution, status: "running"})}
  end

  @doc """
  Run a chain to the end, or to its gate.

  `start/3` then `advance/2` until done, gated, or failed. Pass `approve: true`
  to approve a gate inline — what a builder run does, since the person who
  clicked Run is the person approving.
  """
  @spec run(Chain.t() | ChainVersion.t(), Fixture.t() | map(), keyword()) ::
          {:ok, Run.t()} | {:error, term()}
  def run(chain_or_version, fixture_or_input, opts \\ []) do
    with {:ok, chain_run} <- start(chain_or_version, fixture_or_input, opts) do
      {:ok, loop(chain_run, opts)}
    end
  end

  defp loop(chain_run, opts) do
    case advance(chain_run, opts) do
      {:advanced, run} ->
        loop(run, opts)

      {:gated, run, _step} ->
        if Keyword.get(opts, :approve, false) do
          {:ok, run} = approve(run, Keyword.get(opts, :actor))
          loop(run, opts)
        else
          run
        end

      {:done, run} ->
        run

      {:failed, run, _step, _reason} ->
        run
    end
  end

  @doc """
  Reopen a failed chain run so `advance/2` tries the failed step again.

  What a host's job retry means: the steps already recorded stay recorded,
  and the next advance re-attempts the one that failed. The failed attempts
  stay on the run too.
  """
  @spec retry(Run.t()) :: {:ok, Run.t()} | {:error, term()}
  def retry(%Run{status: "error"} = chain_run),
    do: Runs.close(chain_run, %{status: "running", error: nil})

  def retry(%Run{} = chain_run), do: {:ok, chain_run}

  @doc "The step runs of a chain run, in order, every attempt included."
  @spec steps(Run.t()) :: [Run.t()]
  def steps(%Run{} = chain_run) do
    chain_run |> Runs.children() |> Enum.sort_by(&{&1.step_position, &1.seq})
  end

  ## One step ------------------------------------------------------------------

  defp run_step(chain_run, step, opts) do
    Host.on_step(:started, chain_run, step, %{})

    case attempt(chain_run, step, nil, repair_max(step), opts) do
      {:ok, step_run, chain_run} ->
        chain_run = record_step(chain_run, step, step_run)

        Host.on_step(:completed, chain_run, step, %{
          run: step_run,
          output: Run.response_text(step_run)
        })

        {:advanced, chain_run}

      {:error, reason, chain_run} ->
        message = "step #{step["position"]} (#{step["name"]}): #{reason}"
        chain_run = close(chain_run, %{status: "error", error: message})
        Host.on_step(:failed, chain_run, step, %{reason: reason})
        {:failed, chain_run, step, reason}
    end
  end

  # Run, verify, and repair within the cap. A repair re-runs the named step —
  # this one by default — with the failure appended to its user turn, then
  # re-runs this step if the repair was elsewhere, then verifies again.
  defp attempt(chain_run, step, extra, repairs_left, opts) do
    with {:ok, step_run} <- execute(chain_run, step, extra, opts),
         chain_run = note_attempt(chain_run, step, step_run),
         :ok <- verify(chain_run, step) do
      {:ok, step_run, chain_run}
    else
      {:error, reason} when is_binary(reason) ->
        {:error, reason, chain_run}

      {:verify_failed, text, chain_run} when repairs_left > 0 ->
        Host.on_step(:repairing, chain_run, step, %{reason: text, left: repairs_left})
        repair(chain_run, step, text, repairs_left, opts)

      {:verify_failed, text, chain_run} ->
        {:error, "did not verify after #{repair_max(step)} repair(s): #{text}", chain_run}
    end
  end

  defp repair(chain_run, step, text, repairs_left, opts) do
    repair_step = repair_target(chain_run, step)

    if repair_step["position"] == step["position"] do
      attempt(chain_run, step, repair_prompt(text), repairs_left - 1, opts)
    else
      # Fix elsewhere, then try this step again — a plan that fails because
      # the generator wrote something wrong is repaired at the generator.
      case execute(chain_run, repair_step, repair_prompt(text), opts) do
        {:ok, repair_run} ->
          chain_run =
            chain_run
            |> note_attempt(repair_step, repair_run)
            |> record_step(repair_step, repair_run)

          attempt(chain_run, step, nil, repairs_left - 1, opts)

        {:error, reason} ->
          {:error, "repair at #{repair_step["name"]} failed: #{reason}", chain_run}
      end
    end
  end

  defp execute(chain_run, step, extra, opts) do
    version = version!(chain_run)

    with {:ok, definition} <- Chains.resolve_step(version, step) do
      input = build_input(chain_run, step, extra)
      mode = mode(chain_run)
      attempts = attempts_so_far(chain_run, step) + 1

      run_opts =
        [
          mode: mode,
          tool_stubs: chain_run.execution["tool_stubs"] || %{},
          parent_run_id: chain_run.id,
          chain_run_id: chain_run.id,
          step_position: step["position"],
          step_name: step["name"],
          label: step_label(step, attempts),
          target: current_target(chain_run),
          actor: Keyword.get(opts, :actor),
          trusted: chain_run.execution["trusted"] == true
        ]
        |> Keyword.merge(host_build_opts(chain_run, step, mode))

      case Runs.run(Subject.of(chain_run), definition, input, run_opts) do
        {:ok, %Run{status: "completed"} = step_run} -> {:ok, step_run}
        {:ok, %Run{} = step_run} -> {:error, step_run.error || step_run.status}
        {:error, reason} -> {:error, inspect(reason)}
      end
    else
      {:error, reason} -> {:error, "could not resolve the step's definition: #{inspect(reason)}"}
    end
  end

  # A host's `:tools` are its real implementations; in a mode that does not
  # execute tools they are dropped, so the runtime stubs by contract name.
  defp host_build_opts(chain_run, step, mode) do
    opts = Host.build_opts(chain_run, step)
    if mode == :integration, do: opts, else: Keyword.delete(opts, :tools)
  end

  defp verify(chain_run, step) do
    case step["verify"] do
      nil ->
        :ok

      name ->
        case Host.verify(chain_run, step, name) do
          :ok -> :ok
          {:error, text} -> {:verify_failed, to_string(text), chain_run}
        end
    end
  end

  defp repair_target(chain_run, step) do
    case get_in(step, ["repair", "step"]) do
      nil -> step
      name -> Enum.find(version!(chain_run).steps, step, &(&1["name"] == name))
    end
  end

  defp repair_max(%{"repair" => %{"max" => max}}) when is_integer(max) and max >= 0, do: max
  defp repair_max(%{"repair" => %{}}), do: @default_repair_max
  defp repair_max(_step), do: 0

  defp repair_prompt(text) do
    "\n\n# Fix these errors (required)\n" <>
      "Your previous output produced the errors below when checked. Fix EVERY " <>
      "error. Do not stop until all are fixed.\n\n```\n#{text}\n```"
  end

  ## Input --------------------------------------------------------------------

  # The messages a step is sent, by the step's hand-off, plus the context its
  # prompt renders from: the fixture's, then the host's on top.
  defp build_input(chain_run, step, extra) do
    input = chain_run.request["input"] || %{}
    prior = completed_outputs(chain_run)

    messages =
      case {step["handoff"] || "accumulate", prior} do
        {"last_message", []} ->
          input["messages"] || []

        {"last_message", outputs} ->
          [%{"role" => "user", "content" => (List.last(outputs) |> elem(1)) <> (extra || "")}]

        {_, _} ->
          [%{"role" => "user", "content" => accumulate(input, prior, step) <> (extra || "")}]
      end

    context = Map.merge(input["context"] || %{}, stringify(Host.step_context(chain_run, step)))

    input
    |> Map.put("messages", messages)
    |> Map.put("context", context)
    |> Map.delete("tools")
  end

  # The chain's input, every prior output under its step's name, and a task
  # line — the shape a step's prompt is written against.
  defp accumulate(input, prior, step) do
    input_block =
      (input["messages"] || [])
      |> Enum.map(&message_text/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    prior_block =
      case prior do
        [] ->
          nil

        outputs ->
          "# Prior step outputs\n\n" <>
            Enum.map_join(outputs, "\n\n", fn {name, text} -> "## #{name}\n\n#{text}" end)
      end

    [
      input_block,
      prior_block,
      "# Your task\nYou are the \"#{step["name"]}\" step. Use the context above."
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp message_text(%{"role" => "user", "content" => content}) when is_binary(content),
    do: content

  defp message_text(%{"role" => role, "content" => content}) when is_binary(content),
    do: "#{role}: #{content}"

  defp message_text(content) when is_binary(content), do: content
  defp message_text(_), do: ""

  ## Record -------------------------------------------------------------------

  # Every attempt is remembered, so a step that repaired twice shows three
  # runs; the completed list is what advancing reads.
  defp note_attempt(chain_run, step, step_run) do
    attempts =
      Map.update(
        chain_run.execution["attempts"] || %{},
        to_string(step["position"]),
        [step_run.id],
        &(&1 ++ [step_run.id])
      )

    interactions =
      (chain_run.execution["interactions"] || []) ++
        ((step_run.execution || %{})["interactions"] || [])

    close(chain_run, %{
      execution:
        chain_run.execution
        |> Map.put("attempts", attempts)
        |> Map.put("interactions", interactions)
    })
  end

  defp record_step(chain_run, step, step_run) do
    entry = %{
      "position" => step["position"],
      "name" => step["name"],
      "run_id" => step_run.id,
      "status" => "completed",
      "output" => Run.response_text(step_run),
      "attempts" => attempts_so_far(chain_run, step)
    }

    steps =
      (chain_run.execution["steps"] || [])
      |> Enum.reject(&(&1["position"] == step["position"]))
      |> Kernel.++([entry])
      |> Enum.sort_by(& &1["position"])

    close(chain_run, %{
      execution: Map.put(chain_run.execution, "steps", steps),
      response: step_run.response || %{"content" => entry["output"]},
      token_usage: add_usage(chain_run.token_usage, step_run.token_usage),
      latency_ms: (chain_run.latency_ms || 0) + (step_run.latency_ms || 0)
    })
  end

  defp complete(chain_run) do
    close(chain_run, %{status: "completed"})
  end

  defp add_usage(a, b) do
    Map.merge(a || %{}, b || %{}, fn
      _k, x, y when is_number(x) and is_number(y) -> x + y
      _k, _x, y -> y
    end)
  end

  defp attempts_so_far(chain_run, step) do
    length(get_in(chain_run.execution, ["attempts", to_string(step["position"])]) || [])
  end

  defp completed_outputs(chain_run) do
    (chain_run.execution["steps"] || [])
    |> Enum.filter(&(&1["status"] == "completed"))
    |> Enum.sort_by(& &1["position"])
    |> Enum.map(&{&1["name"], &1["output"] || ""})
  end

  defp next_step(chain_run) do
    done =
      chain_run.execution["steps"]
      |> List.wrap()
      |> Enum.filter(&(&1["status"] == "completed"))
      |> Enum.map(& &1["position"])

    version!(chain_run).steps
    |> Enum.sort_by(& &1["position"])
    |> Enum.find(&(&1["position"] not in done))
  end

  defp gated?(chain_run, %{"gate" => "approval"}), do: chain_run.execution["approved"] != true
  defp gated?(_chain_run, _step), do: false

  defp close(chain_run, attrs) do
    {:ok, run} = Runs.close(chain_run, attrs)
    run
  end

  defp close_if(%Run{status: status} = chain_run, status, attrs), do: close(chain_run, attrs)
  defp close_if(chain_run, _status, _attrs), do: chain_run

  defp version!(chain_run), do: Config.repo!().get!(ChainVersion, chain_run.version_id)

  defp version_of(%ChainVersion{} = version), do: {:ok, version}

  defp version_of(%Chain{key: key}) do
    case Chains.active_version(key) do
      nil -> {:error, :no_active_version}
      version -> {:ok, version}
    end
  end

  defp resolve_input(%Fixture{} = fixture), do: {fixture.id, fixture.input}
  defp resolve_input(input) when is_map(input), do: {nil, input}

  defp target_opts(opts, version) do
    case Keyword.get(opts, :target) do
      nil -> [target: {:chain_version, version.version}]
      _ -> opts
    end
  end

  defp current_target(%Run{target_kind: nil}), do: nil

  defp current_target(%Run{target_kind: kind, target_ref: ref}),
    do: {String.to_existing_atom(kind), ref}

  defp mode(%Run{execution: %{"mode" => mode}}), do: String.to_existing_atom(mode)
  defp mode(_run), do: :replay

  defp step_label(step, 1), do: "step #{step["position"]} · #{step["name"]}"
  defp step_label(step, n), do: "step #{step["position"]} · #{step["name"]} · attempt #{n}"

  defp actor_id(opts) do
    case Keyword.get(opts, :actor) do
      %{id: id} -> id
      _ -> nil
    end
  end

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp stringify(_), do: %{}
end

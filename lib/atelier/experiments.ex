defmodule Atelier.Experiments do
  @moduledoc """
  Iterating on one interaction: change one thing, run it, see whether it is
  better, keep everything.

  An experiment is a grouping over runs (`Atelier.Runs`). Seeding one from a
  captured trace copies the interaction's input into a fixture and its
  request and response into a **baseline run**, so the experiment outlives the
  trace and the baseline compares to every variant the way any two runs do.
  Each variant is a replay run of a working-copy definition — the prompt, the
  model, and the parameters as edited — against the fixture, forked from
  whichever run it was edited from. Re-running an unchanged variant appends a
  sample, because one answer from a stochastic system is an anecdote.

  Runs are append-only, as everywhere in the library: an experiment cannot
  be edited into agreement with its conclusion. What it adds to the runs is
  the question — a title and a hypothesis — and, eventually, the chosen
  answer, which becomes the agent's draft in one step.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query, only: [from: 2]

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Definition
  alias Atelier.Definitions
  alias Atelier.Drafts
  alias Atelier.Fixtures
  alias Atelier.Runs
  alias Atelier.Schema.Agent
  alias Atelier.Schema.Experiment
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.Run
  alias Atelier.Subject

  @export_format 1
  @providers ~w(anthropic openai google mistral deepseek grok ollama)

  ## PubSub -------------------------------------------------------------------

  @doc "The topic carrying one experiment's changes."
  @spec topic(String.t()) :: String.t()
  def topic(experiment_id), do: "atelier:experiment:#{experiment_id}"

  @doc "Subscribe the calling process to an experiment's changes."
  @spec subscribe(String.t()) :: :ok | {:error, term()}
  def subscribe(experiment_id),
    do: Phoenix.PubSub.subscribe(Config.pubsub!(), topic(experiment_id))

  defp broadcast(experiment_id, event) do
    Phoenix.PubSub.broadcast(Config.pubsub!(), topic(experiment_id), {:atelier_experiment, event})
  end

  ## Reads --------------------------------------------------------------------

  @doc """
  Experiments, newest first.

  Options: `:agent_id` or `:agent_key` to scope to one agent, `:status`,
  `:limit`.
  """
  @spec list(keyword()) :: [Experiment.t()]
  def list(opts \\ []) do
    query = from(e in Experiment, order_by: [desc: e.inserted_at])

    query =
      Enum.reduce(opts, query, fn
        {:agent_id, id}, q when is_binary(id) -> from(e in q, where: e.agent_id == ^id)
        {:agent_key, key}, q when is_binary(key) -> scope_to_key(q, key)
        {:status, status}, q when is_binary(status) -> from(e in q, where: e.status == ^status)
        {:limit, limit}, q when is_integer(limit) -> from(e in q, limit: ^limit)
        _other, q -> q
      end)

    repo().all(query)
  end

  defp scope_to_key(query, key) do
    case Definitions.get_agent_by_key(key) do
      nil -> from(e in query, where: false)
      agent -> from(e in query, where: e.agent_id == ^agent.id)
    end
  end

  @doc "One experiment, or nil."
  @spec get(String.t()) :: Experiment.t() | nil
  def get(id), do: repo().get(Experiment, id)

  @doc "One experiment, raising when missing."
  @spec get!(String.t()) :: Experiment.t()
  def get!(id), do: repo().get!(Experiment, id)

  @doc "The experiment's runs, oldest first: the baseline, then everything tried."
  @spec runs(Experiment.t()) :: [Run.t()]
  def runs(%Experiment{id: id}), do: Runs.for_experiment(id)

  @doc "The baseline run — what was captured — or nil for a blank experiment."
  @spec baseline(Experiment.t()) :: Run.t() | nil
  def baseline(%Experiment{baseline_run_id: nil}), do: nil
  def baseline(%Experiment{baseline_run_id: id}), do: Runs.get(id)

  @doc "The experiment's fixture: the frozen input every run is against."
  @spec fixture(Experiment.t()) :: Fixture.t() | nil
  def fixture(%Experiment{fixture_id: nil}), do: nil
  def fixture(%Experiment{fixture_id: id}), do: Fixtures.get(id)

  @doc "The experiment's agent."
  @spec agent(Experiment.t()) :: Agent.t() | nil
  def agent(%Experiment{agent_id: id}), do: repo().get(Agent, id)

  @doc "Run counts and spend so far, for the header."
  @spec totals(Experiment.t()) :: map()
  def totals(%Experiment{} = experiment) do
    runs = runs(experiment)
    completed = Enum.filter(runs, &(&1.status == "completed"))

    %{
      runs: length(runs),
      completed: length(completed),
      input_tokens: sum_usage(completed, "input"),
      output_tokens: sum_usage(completed, "output"),
      estimated_cost: completed |> Enum.map(&(&1.estimated_cost || 0.0)) |> Enum.sum()
    }
  end

  defp sum_usage(runs, key) do
    runs |> Enum.map(fn run -> get_in(run.token_usage || %{}, [key]) || 0 end) |> Enum.sum()
  end

  ## Creation -----------------------------------------------------------------

  @doc """
  Start an experiment from a captured `llm_interaction`.

  The interaction's input becomes a fixture on the trace's agent and its
  request and response become the baseline run — copies, so pruning the trace
  cannot orphan the experiment. Refused with `{:error, :no_agent}` for a trace
  the builder cannot place: an experiment is about an agent, and a trace from
  nothing the builder has adopted has nowhere to put its runs.

  Options: `:title`, `:hypothesis`, `:created_by`.
  """
  @spec create_from_trace(map(), map(), keyword()) :: {:ok, Experiment.t()} | {:error, term()}
  def create_from_trace(trace, event, opts \\ [])

  def create_from_trace(trace, %{type: "llm_interaction"} = event, opts) do
    case trace.agent_key && Definitions.get_agent_by_key(trace.agent_key) do
      nil ->
        {:error, :no_agent}

      %Agent{} = agent ->
        payload = event.payload || %{}
        request = payload["request"] || %{}
        short = String.slice(trace.id, 0, 8)

        repo().transaction(fn ->
          {:ok, experiment} =
            insert(%{
              agent_id: agent.id,
              title: Keyword.get(opts, :title) || "#{trace.kind} · turn #{event.seq}",
              hypothesis: Keyword.get(opts, :hypothesis),
              origin: "trace",
              source: %{
                "trace_id" => trace.id,
                "event_id" => event.id,
                "kind" => trace.kind,
                "agent_key" => trace.agent_key
              },
              created_by: Keyword.get(opts, :created_by)
            })

          # Named by the experiment, so two experiments from the same turn do
          # not fight over one fixture name.
          {:ok, fixture} =
            Fixtures.from_interaction(request,
              agent_id: agent.id,
              name: "experiment #{short(experiment.id)} · trace #{short} · turn #{event.seq}",
              description: "Captured from trace #{trace.id}",
              source_ref: %{"trace_id" => trace.id, "event_id" => event.id}
            )

          {:ok, baseline} =
            record_baseline(experiment, agent, fixture, request, payload["response"] || %{},
              token_usage: payload["token_usage"],
              latency_ms: payload["latency_ms"]
            )

          {:ok, experiment} =
            update_fields(experiment, %{fixture_id: fixture.id, baseline_run_id: baseline.id})

          experiment
        end)
    end
  end

  def create_from_trace(_trace, _event, _opts), do: {:error, :not_an_interaction}

  @doc """
  Start an experiment from a prompt, on an agent that exists or one authored
  on the spot.

  `attrs` carries `title`, optional `hypothesis`, and either `agent_key`
  (an adopted agent) or `new_agent` — a map with `key` and `name` — plus the
  prompt to start from: `system_prompt`, `provider`, `model`, `temperature`,
  and `messages`. A new agent is created through `Atelier.Definitions.create_agent/3`
  with that prompt as its first draft, which is what "before it exists in
  code" means now: it exists, as a draft, from the first run.

  There is no baseline run. The editor starts from the prompt given, and the
  first run is the first thing to compare against.
  """
  @spec create_blank(map(), Actor.t(), keyword()) :: {:ok, Experiment.t()} | {:error, term()}
  def create_blank(attrs, %Actor{} = actor, opts \\ []) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    with {:ok, agent} <- agent_for_blank(attrs, actor) do
      repo().transaction(fn ->
        {:ok, experiment} =
          insert(%{
            agent_id: agent.id,
            title: blank_to_nil(attrs["title"]) || "Untitled experiment",
            hypothesis: blank_to_nil(attrs["hypothesis"]),
            origin: "blank",
            source: %{"starting_prompt" => starting_request(attrs)},
            created_by: Keyword.get(opts, :created_by) || actor.id
          })

        input = %{"messages" => List.wrap(attrs["messages"]), "tools" => [], "context" => %{}}
        {:ok, experiment} = attach_fixture(experiment, agent, input, "manual")
        experiment
      end)
    end
  end

  # An existing agent by key, else one authored now with the prompt as its
  # first draft. Authoring needs the draft permission, which create_agent checks.
  defp agent_for_blank(%{"agent_key" => key} = _attrs, _actor)
       when is_binary(key) and key != "" do
    case Definitions.get_agent_by_key(key) do
      nil -> {:error, {:unknown_agent, key}}
      agent -> {:ok, agent}
    end
  end

  defp agent_for_blank(%{"new_agent" => %{} = new_agent} = attrs, actor) do
    new_agent = Map.new(new_agent, fn {k, v} -> {to_string(k), v} end)

    case Definitions.create_agent(
           %{
             "key" => new_agent["key"],
             "name" => new_agent["name"],
             "system_prompt" => attrs["system_prompt"] || "",
             "provider" => attrs["provider"],
             "model" => attrs["model"],
             "temperature" => attrs["temperature"]
           },
           actor,
           changelog: "Authored from an experiment"
         ) do
      {:ok, agent, _draft} -> {:ok, agent}
      {:error, reason} -> {:error, reason}
    end
  end

  defp agent_for_blank(_attrs, _actor), do: {:error, :no_agent}

  defp starting_request(attrs) do
    %{
      "provider" => attrs["provider"],
      "model" => attrs["model"],
      "params" => params(attrs["temperature"]),
      "system" => attrs["system_prompt"] || ""
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  ## Running ------------------------------------------------------------------

  @doc """
  The editable request a run was made from: provider, model, temperature,
  system prompt, messages, tools. For a blank experiment with no runs yet,
  the starting prompt it was created with over the agent's current definition.
  """
  @spec request_of(Experiment.t(), Run.t() | nil) :: map()
  def request_of(%Experiment{} = experiment, nil) do
    fixture = fixture(experiment)
    starting = experiment.source["starting_prompt"] || %{}

    definition =
      case agent(experiment) do
        nil -> nil
        agent -> agent |> Drafts.definition() |> ok_or_nil()
      end

    model = (definition && definition.model) || %{}

    %{
      "provider" => starting["provider"] || model["provider"],
      "model" => starting["model"] || model["model"],
      "params" => starting["params"] || params(model["temperature"]),
      "system" => starting["system"] || (definition && definition.system_prompt) || "",
      "messages" => (fixture && fixture.input["messages"]) || [],
      "tools" => (fixture && fixture.input["tools"]) || []
    }
  end

  def request_of(%Experiment{}, %Run{request: request}) when is_map(request) do
    Map.take(request, ~w(provider model params system messages tools))
  end

  defp ok_or_nil({:ok, value}), do: value
  defp ok_or_nil(_), do: nil

  @doc """
  Run an edited request as a variant of the experiment.

  `request` is the editor's shape — `provider`, `model`, `params`, `system`,
  `messages`, `tools` — and becomes a working-copy definition against the
  experiment's fixture, or against the edited messages when they differ from
  it. One replay call, through the configured runtime, which is where a host
  decides whether this node may spend.

  Options: `:parent_run_id` (which run this was edited from), `:label`,
  `:actor`.
  """
  @spec run(Experiment.t(), map(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def run(%Experiment{} = experiment, request, opts \\ []) when is_map(request) do
    with %Agent{} = agent <- agent(experiment) || {:error, :no_agent},
         {:ok, definition} <- definition_for(agent, request) do
      result =
        Runs.run(Subject.agent(agent), definition, input_for(experiment, request),
          mode: :replay,
          experiment_id: experiment.id,
          parent_run_id: Keyword.get(opts, :parent_run_id),
          label: Keyword.get(opts, :label),
          target: {:experiment, experiment.id},
          actor: Keyword.get(opts, :actor)
        )

      with {:ok, run} <- result do
        broadcast(experiment.id, {:run, run})
        {:ok, run}
      end
    end
  end

  @doc "Run `run`'s request again, as a sibling sample of it."
  @spec sample(Experiment.t(), Run.t(), keyword()) :: {:ok, Run.t()} | {:error, term()}
  def sample(%Experiment{} = experiment, %Run{} = run, opts \\ []) do
    run(
      experiment,
      request_of(experiment, run),
      Keyword.merge(opts, parent_run_id: run.parent_run_id || run.id)
    )
  end

  # The working copy: the request's prompt and model over the agent's key. No
  # context variables — the prompt here is the rendered one, as it was sent.
  defp definition_for(agent, request) do
    params = request["params"] || %{}

    Definition.new(%{
      agent_key: agent.key,
      system_prompt: request["system"] || "",
      model:
        %{
          "provider" => request["provider"],
          "model" => request["model"],
          "temperature" => params["temperature"],
          "max_tokens" => params["max_tokens"]
        }
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()
    })
  end

  # The fixture when the input is unchanged, so the run says which fixture it
  # was; an inline input when the messages or the offered tools were edited.
  defp input_for(experiment, request) do
    messages = List.wrap(request["messages"])
    tools = List.wrap(request["tools"])

    case fixture(experiment) do
      %Fixture{input: input} = fixture ->
        if (input["messages"] || []) == messages and (input["tools"] || []) == tools do
          fixture
        else
          %{"messages" => messages, "tools" => tools, "context" => input["context"] || %{}}
        end

      nil ->
        %{"messages" => messages, "tools" => tools, "context" => %{}}
    end
  end

  # A baseline is a completed run that nobody ran here: the captured request
  # and response, frozen, under the same definition hash a re-run of the same
  # request would get — so the first unchanged re-run reads as a sample.
  defp record_baseline(experiment, agent, fixture, request, response, extra) do
    with {:ok, definition} <- definition_for(agent, request) do
      subject = Subject.agent(agent)
      content = response["content"] || ""

      Runs.insert(
        subject
        |> Subject.columns()
        |> Map.merge(%{
          seq: Runs.next_seq(subject),
          label: "baseline",
          experiment_id: experiment.id,
          fixture_id: fixture.id,
          definition_hash: Definition.content_hash(definition),
          target_kind: "experiment",
          target_ref: experiment.id,
          mode: "replay",
          status: "completed",
          request: request,
          response: %{"content" => content},
          execution: %{
            "mode" => "replay",
            "interactions" => [
              %{
                "request" => request,
                "response" => %{"content" => content},
                "tool_calls" => response["tool_calls"] || [],
                "tool_results" => [],
                "token_usage" => extra[:token_usage] || %{},
                "latency_ms" => extra[:latency_ms]
              }
            ],
            "middleware" => [],
            "stubbed_tools" => []
          },
          token_usage: extra[:token_usage] || %{},
          latency_ms: extra[:latency_ms]
        })
      )
    end
  end

  ## Review -------------------------------------------------------------------

  @doc "Rate a run or leave a note. Never the request or the response."
  @spec review_run(Experiment.t(), Run.t(), map()) :: {:ok, Run.t()} | {:error, term()}
  def review_run(%Experiment{id: id}, %Run{experiment_id: id} = run, attrs) do
    with {:ok, run} <- Runs.review(run, attrs) do
      broadcast(id, {:run, run})
      {:ok, run}
    end
  end

  def review_run(%Experiment{}, %Run{}, _attrs), do: {:error, :not_in_experiment}

  @doc "Title, hypothesis, or status."
  @spec update(Experiment.t(), map()) :: {:ok, Experiment.t()} | {:error, Ecto.Changeset.t()}
  def update(%Experiment{} = experiment, attrs) do
    with {:ok, updated} <- experiment |> Experiment.review_changeset(attrs) |> repo().update() do
      broadcast(updated.id, {:experiment, updated})
      {:ok, updated}
    end
  end

  @doc "Mark a run as the answer. The experiment is resolved by it."
  @spec choose(Experiment.t(), Run.t() | String.t()) ::
          {:ok, Experiment.t()} | {:error, term()}
  def choose(%Experiment{} = experiment, %Run{id: id}), do: choose(experiment, id)

  def choose(%Experiment{} = experiment, run_id) when is_binary(run_id) do
    case Runs.get(run_id) do
      %Run{experiment_id: eid} when eid == experiment.id ->
        update(experiment, %{chosen_run_id: run_id, status: "resolved"})

      _ ->
        {:error, :not_in_experiment}
    end
  end

  @doc "Close an experiment without an answer."
  @spec close(Experiment.t()) :: {:ok, Experiment.t()} | {:error, term()}
  def close(%Experiment{} = experiment), do: update(experiment, %{status: "abandoned"})

  @doc """
  Delete an experiment. Its runs stay, no longer grouped; its fixture stays.

  Work product, deleted by hand only — nothing sweeps experiments.
  """
  @spec delete(Experiment.t()) :: {:ok, Experiment.t()} | {:error, term()}
  def delete(%Experiment{} = experiment), do: repo().delete(experiment)

  @doc """
  Put a run's prompt and model on the agent's draft, so it can go through a
  change request like any other edit.

  Opens the draft if there is none, refuses if somebody else holds it. The
  draft keeps its tools, middleware, and context variables; only the prompt
  and the model change. The prompt lands as it was sent — rendered — so any
  `{{variable}}` the draft used has to be put back before publishing, and the
  editor says so.
  """
  @spec to_draft(Experiment.t(), Run.t(), Actor.t()) ::
          {:ok, Atelier.Schema.Version.t()} | {:error, term()}
  def to_draft(%Experiment{} = experiment, %Run{} = run, %Actor{} = actor) do
    with %Agent{} = agent <- agent(experiment) || {:error, :no_agent},
         {:ok, draft} <- Drafts.open(agent, actor),
         {:ok, current} <- Drafts.definition(agent),
         {:ok, working} <- definition_for(agent, run.request) do
      Drafts.update(
        draft,
        %{current | system_prompt: working.system_prompt, model: working.model},
        actor
      )
    end
  end

  ## Export and import --------------------------------------------------------

  @doc """
  The whole experiment as a JSON-safe, round-trippable map: the agent's key,
  the fixture, and every run with its request, response, and review.

  Sharing is this file: a reviewer imports it, runs their own variants on
  their own keys, and sends it back.
  """
  @spec export(Experiment.t()) :: map()
  def export(%Experiment{} = experiment) do
    agent = agent(experiment)
    fixture = fixture(experiment)

    %{
      "format" => @export_format,
      "kind" => "experiment",
      "exported_at" => DateTime.utc_now(),
      "experiment" => %{
        "id" => experiment.id,
        "agent_key" => agent && agent.key,
        "title" => experiment.title,
        "hypothesis" => experiment.hypothesis,
        "status" => experiment.status,
        "origin" => experiment.origin,
        "source" => experiment.source,
        "baseline_run_id" => experiment.baseline_run_id,
        "chosen_run_id" => experiment.chosen_run_id,
        "inserted_at" => experiment.inserted_at
      },
      "fixture" =>
        fixture && %{"name" => fixture.name, "input" => fixture.input, "source" => fixture.source},
      "runs" => experiment |> runs() |> Enum.map(&run_json/1)
    }
  end

  defp run_json(%Run{} = run) do
    %{
      "id" => run.id,
      "seq" => run.seq,
      "label" => run.label,
      "parent_run_id" => run.parent_run_id,
      "request" => run.request,
      "response" => run.response,
      "status" => run.status,
      "error" => run.error,
      "latency_ms" => run.latency_ms,
      "token_usage" => run.token_usage,
      "estimated_cost" => run.estimated_cost,
      "rating" => run.rating,
      "notes" => run.notes,
      "inserted_at" => run.inserted_at
    }
  end

  @doc """
  Import an exported experiment.

  **Untrusted input.** Provider names go through an allowlist rather than
  `String.to_atom/1`, any API key in a request is dropped, and an in-flight
  status does not survive: an imported run either completed elsewhere or is
  a request nobody has run here. The agent is found by key, or authored by
  `actor` when this node has never seen it — which needs the draft permission.
  """
  @spec import(map(), Actor.t(), keyword()) :: {:ok, Experiment.t()} | {:error, term()}
  def import(payload, actor, opts \\ [])

  def import(%{"format" => @export_format, "experiment" => %{} = exported} = payload, actor, opts) do
    key = sanitize_string(exported["agent_key"])

    with {:ok, agent} <- agent_for_import(key, actor) do
      repo().transaction(fn ->
        subject = Subject.agent(agent)

        {:ok, experiment} =
          insert(%{
            agent_id: agent.id,
            title: sanitize_string(exported["title"]) || "Imported experiment",
            hypothesis: sanitize_string(exported["hypothesis"]),
            origin: "import",
            source: take_map(exported["source"]),
            imported_from: %{
              "experiment_id" => sanitize_string(exported["id"]),
              "exported_at" => sanitize_string(payload["exported_at"]),
              "agent_key" => key
            },
            created_by: Keyword.get(opts, :created_by) || actor.id
          })

        {:ok, experiment} =
          attach_fixture(experiment, agent, sanitize_input(payload["fixture"]), "import")

        fixture = fixture(experiment)

        # Old ids map to new ones so the fork tree, the baseline, and the
        # chosen run survive the crossing.
        {ids, _} =
          payload
          |> Map.get("runs", [])
          |> Enum.filter(&is_map/1)
          |> Enum.sort_by(&(sanitize_integer(&1["seq"]) || 0))
          |> Enum.reduce({%{}, nil}, fn exported_run, {ids, _} ->
            {:ok, run} = import_run(experiment, agent, subject, fixture, exported_run, ids)
            {Map.put(ids, exported_run["id"], run.id), run}
          end)

        {:ok, experiment} =
          update_fields(experiment, %{
            baseline_run_id: Map.get(ids, exported["baseline_run_id"]),
            chosen_run_id: Map.get(ids, exported["chosen_run_id"])
          })

        experiment
      end)
    end
  end

  def import(%{"format" => format}, _actor, _opts), do: {:error, {:unsupported_format, format}}
  def import(_payload, _actor, _opts), do: {:error, :invalid_export}

  defp agent_for_import(nil, _actor), do: {:error, :no_agent}

  defp agent_for_import(key, actor) do
    case Definitions.get_agent_by_key(key) do
      %Agent{} = agent ->
        {:ok, agent}

      nil ->
        case Definitions.create_agent(%{"key" => key, "name" => key}, actor,
               changelog: "Authored by importing an experiment"
             ) do
          {:ok, agent, _draft} -> {:ok, agent}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp import_run(experiment, agent, subject, fixture, exported_run, ids) do
    request = sanitize_request(exported_run["request"])

    definition_hash =
      case definition_for(agent, request) do
        {:ok, definition} -> Definition.content_hash(definition)
        _ -> nil
      end

    same_input? =
      fixture != nil and (fixture.input["messages"] || []) == request["messages"] and
        (fixture.input["tools"] || []) == request["tools"]

    Runs.insert(
      subject
      |> Subject.columns()
      |> Map.merge(%{
        seq: Runs.next_seq(subject),
        label: sanitize_string(exported_run["label"]),
        parent_run_id: Map.get(ids, exported_run["parent_run_id"]),
        experiment_id: experiment.id,
        fixture_id: if(same_input?, do: fixture.id),
        definition_hash: definition_hash,
        target_kind: "experiment",
        target_ref: experiment.id,
        mode: "replay",
        status: import_status(exported_run["status"]),
        error: sanitize_string(exported_run["error"]),
        request: request,
        response: take_map_or_nil(exported_run["response"]),
        latency_ms: sanitize_integer(exported_run["latency_ms"]),
        token_usage: take_map(exported_run["token_usage"]),
        estimated_cost: sanitize_number(exported_run["estimated_cost"])
      })
    )
    |> case do
      {:ok, run} ->
        Runs.review(run, %{
          rating: sanitize_rating(exported_run["rating"]),
          notes: sanitize_string(exported_run["notes"])
        })

      other ->
        other
    end
  end

  # A run that finished elsewhere keeps its result; anything else is a request
  # nobody has run here, which is what `pending` means.
  defp import_status(status) when status in ["completed", "error"], do: status
  defp import_status(_), do: "pending"

  defp sanitize_request(request) when is_map(request) do
    %{
      "provider" => sanitize_provider(request["provider"]),
      "model" => sanitize_string(request["model"]),
      "params" => request["params"] |> take_map() |> Map.drop(["api_key"]),
      "system" => sanitize_string(request["system"]) || "",
      "messages" => take_list(request["messages"]),
      "tools" => take_list(request["tools"])
    }
  end

  defp sanitize_request(_), do: %{"messages" => [], "tools" => []}

  defp sanitize_provider(name) when is_binary(name) and name in @providers, do: name
  defp sanitize_provider(_), do: nil

  defp sanitize_input(%{"input" => input}) when is_map(input) do
    %{
      "messages" => take_list(input["messages"]),
      "tools" => take_list(input["tools"]),
      "context" => take_map(input["context"])
    }
  end

  defp sanitize_input(_), do: %{"messages" => [], "tools" => [], "context" => %{}}

  ## Internal -----------------------------------------------------------------

  defp insert(attrs), do: %Experiment{} |> Experiment.changeset(attrs) |> repo().insert()

  # A fixture needs a message to be a fixture; an experiment started from a
  # prompt alone has none yet, and runs on its inline input until it does.
  defp attach_fixture(experiment, agent, %{"messages" => [_ | _]} = input, source) do
    {:ok, fixture} =
      Fixtures.create(Subject.agent(agent), %{
        name: "experiment #{short(experiment.id)} · #{experiment.title}",
        input: input,
        source: source
      })

    update_fields(experiment, %{fixture_id: fixture.id})
  end

  defp attach_fixture(experiment, _agent, _input, _source), do: {:ok, experiment}

  defp short(id), do: String.slice(id, 0, 8)

  defp update_fields(experiment, attrs),
    do: experiment |> Experiment.changeset(attrs) |> repo().update()

  defp params(nil), do: %{}
  defp params(temperature) when is_number(temperature), do: %{"temperature" => temperature}

  defp params(temperature) when is_binary(temperature) do
    case Float.parse(temperature) do
      {value, _} -> %{"temperature" => value}
      :error -> %{}
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp blank_to_nil(value), do: value

  defp sanitize_string(value) when is_binary(value), do: value
  defp sanitize_string(_), do: nil
  defp sanitize_integer(value) when is_integer(value), do: value
  defp sanitize_integer(_), do: nil
  defp sanitize_number(value) when is_number(value), do: value / 1
  defp sanitize_number(_), do: nil
  defp sanitize_rating(value) when is_integer(value) and value in 1..5, do: value
  defp sanitize_rating(_), do: nil
  defp take_map(value) when is_map(value), do: value
  defp take_map(_), do: %{}
  defp take_map_or_nil(value) when is_map(value), do: value
  defp take_map_or_nil(_), do: nil
  defp take_list(value) when is_list(value), do: value
  defp take_list(_), do: []

  defp repo, do: Config.repo!()
end

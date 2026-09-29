defmodule Atelier.Fixtures do
  @moduledoc """
  Named, reusable test inputs, for an agent, a tool, or a composition.

  The library deliberately does **not** know how to read a host's captured
  traces — that is the host's schema, and reaching into it is the coupling this
  package exists without. The host reads its own trace, shapes the input, and
  calls `create/1` with `source: "trace"` and a `source_ref` recording where it
  came from.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

  alias Atelier.Actor
  alias Atelier.Config
  alias Atelier.Schema.Fixture
  alias Atelier.Schema.TestCase
  alias Atelier.Subject

  @doc """
  Fixtures for a subject, oldest first.

  An agent's list includes the unattached fixtures — the ones with no agent —
  because those are the shared inputs every agent can be run against. `nil`
  lists everything.
  """
  @spec list(Subject.t() | String.t() | nil) :: [Fixture.t()]
  def list(subject \\ nil)

  def list(nil), do: repo().all(from(f in Fixture, order_by: [asc: f.inserted_at]))

  def list(%Subject{kind: :agent, id: agent_id}) do
    repo().all(
      from(f in Fixture,
        where: f.subject == "agent" and (f.agent_id == ^agent_id or is_nil(f.agent_id)),
        order_by: [asc: f.inserted_at]
      )
    )
  end

  def list(%Subject{} = subject) do
    repo().all(from(f in Fixture, where: ^Subject.where(subject), order_by: [asc: f.inserted_at]))
  end

  def list(agent_id) when is_binary(agent_id), do: list(Subject.agent(agent_id))

  @doc "One fixture by id, or nil."
  @spec get(String.t()) :: Fixture.t() | nil
  def get(id), do: repo().get(Fixture, id)

  @doc """
  Create a fixture.

  Authoring, so it needs `:draft` — a fixture is an input a published agent gets
  tested against, and the person who may only read a prompt may not write one.
  """
  @spec create(map(), Actor.t()) ::
          {:ok, Fixture.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create(attrs, %Actor{} = actor) do
    authorized(actor, fn ->
      %Fixture{}
      |> Fixture.changeset(attrs)
      |> repo().insert()
    end)
  end

  @doc "Create a fixture for a subject: the subject's columns are filled in."
  @spec create(Subject.t(), map(), Actor.t()) ::
          {:ok, Fixture.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def create(%Subject{} = subject, attrs, %Actor{} = actor) do
    attrs
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.merge(Map.new(Subject.columns(subject), fn {k, v} -> {to_string(k), v} end))
    |> create(actor)
  end

  @doc """
  Create a fixture from a captured interaction.

  `interaction` is the host's serialized request — the same shape a replayable
  captured interaction has. Only the input half is kept: the messages that were
  sent and the tool schemas that were offered. The recorded *response* is
  deliberately dropped, because a fixture is a question, and keeping the old
  answer inside it invites comparing a new run against one particular previous
  sample as though that were the truth.
  """
  @spec from_interaction(map(), Actor.t(), keyword()) :: {:ok, Fixture.t()} | {:error, term()}
  def from_interaction(interaction, %Actor{} = actor, opts) when is_map(interaction) do
    create(
      %{
        agent_id: Keyword.get(opts, :agent_id),
        name: Keyword.fetch!(opts, :name),
        description: Keyword.get(opts, :description),
        source: "trace",
        source_ref: Keyword.get(opts, :source_ref, %{}),
        input: %{
          "messages" => Map.get(interaction, "messages") || [],
          "tools" => Map.get(interaction, "tools") || [],
          "context" => Keyword.get(opts, :context, %{})
        }
      },
      actor
    )
  end

  @doc """
  A fixture from a captured turn, with what production answered recorded as
  a run against it.

  The input is the turn's messages and the tools it was offered
  (`from_interaction/2`); the baseline is `Atelier.Runs.record_captured/4`.
  Both or neither. Refused with `{:error, :no_agent}` for a trace from
  nothing the builder has adopted: a fixture is an agent's, and a trace
  without one has nowhere to go.
  """
  @spec from_trace(map(), map(), Actor.t(), keyword()) :: {:ok, Fixture.t()} | {:error, term()}
  def from_trace(trace, event, actor, opts \\ [])

  def from_trace(trace, %{type: "llm_interaction"} = event, %Actor{} = actor, opts) do
    case trace.agent_key && Atelier.Definitions.get_agent_by_key(trace.agent_key) do
      nil ->
        {:error, :no_agent}

      agent ->
        payload = event.payload || %{}
        short = String.slice(trace.id, 0, 8)
        stamp = Calendar.strftime(DateTime.utc_now(), "%H:%M:%S")

        repo().transaction(fn ->
          with {:ok, fixture} <-
                 from_interaction(payload["request"] || %{}, actor,
                   agent_id: agent.id,
                   name:
                     Keyword.get(opts, :name) || "trace #{short} · turn #{event.seq} · #{stamp}",
                   description:
                     Keyword.get(opts, :description) || "Captured from trace #{trace.id}",
                   source_ref: %{"trace_id" => trace.id, "event_id" => event.id}
                 ),
               {:ok, _baseline} <-
                 Atelier.Runs.record_captured(agent, fixture, payload, trace_id: trace.id) do
            fixture
          else
            {:error, reason} -> repo().rollback(reason)
          end
        end)
    end
  end

  def from_trace(_trace, _event, _actor, _opts), do: {:error, :not_an_interaction}

  @doc "Update a fixture's name, description, or input."
  @spec update(Fixture.t(), map(), Actor.t()) ::
          {:ok, Fixture.t()} | {:error, :forbidden | Ecto.Changeset.t()}
  def update(%Fixture{} = fixture, attrs, %Actor{} = actor) do
    authorized(actor, fn ->
      fixture
      |> Fixture.changeset(attrs)
      |> repo().update()
    end)
  end

  @doc "The active cases that run against this fixture."
  @spec dependents(Fixture.t()) :: [TestCase.t()]
  def dependents(%Fixture{id: id}) do
    repo().all(
      from(c in TestCase,
        where: c.fixture_id == ^id and c.status != "retired",
        order_by: [asc: c.inserted_at]
      )
    )
  end

  @doc """
  Delete a fixture. Runs that used it keep their frozen request.

  Refused while an active case depends on it, with the cases named: a case
  whose fixture vanishes reports `not_evaluated` forever, which is the quiet
  failure a regression library exists to avoid. Pass `retire_cases: reason` to
  retire them first, deliberately.
  """
  @spec delete(Fixture.t(), Actor.t(), keyword()) ::
          {:ok, Fixture.t()}
          | {:error, :forbidden | {:in_use, [TestCase.t()]} | Ecto.Changeset.t()}
  def delete(%Fixture{} = fixture, %Actor{} = actor, opts \\ []) do
    authorized(actor, fn ->
      case {dependents(fixture), Keyword.get(opts, :retire_cases)} do
        {[], _} ->
          repo().delete(fixture)

        {cases, nil} ->
          {:error, {:in_use, cases}}

        {cases, reason} ->
          # One transaction: retiring the cases is what makes the delete legal,
          # so a delete that failed after them would leave a fixture still there
          # with its cases retired out from under it.
          repo().transaction(fn ->
            Enum.each(cases, fn test_case ->
              {:ok, _} = Atelier.Tests.retire(test_case, reason, actor)
            end)

            case repo().delete(fixture) do
              {:ok, fixture} -> fixture
              {:error, reason} -> repo().rollback(reason)
            end
          end)
      end
    end)
  end

  # Every write here is authoring. `:forbidden` rather than a raise, because a
  # screen has to be able to say no without crashing the LiveView that asked.
  defp authorized(%Actor{} = actor, fun) do
    if Actor.can?(actor, :draft), do: fun.(), else: {:error, :forbidden}
  end

  defp repo, do: Config.repo!()
end

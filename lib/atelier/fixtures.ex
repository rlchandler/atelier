defmodule Atelier.Fixtures do
  @moduledoc """
  Named, reusable test inputs, for an agent, a tool, or a chain.

  The library deliberately does **not** know how to read a host's captured
  traces — that is the host's schema, and reaching into it is the coupling this
  package exists without. The host reads its own trace, shapes the input, and
  calls `create/1` with `source: "trace"` and a `source_ref` recording where it
  came from.

  Internal. The public API is `Atelier`.
  """

  import Ecto.Query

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
    repo().all(
      from(f in Fixture, where: ^Subject.where(subject), order_by: [asc: f.inserted_at])
    )
  end

  def list(agent_id) when is_binary(agent_id), do: list(Subject.agent(agent_id))

  @doc "One fixture by id, or nil."
  @spec get(String.t()) :: Fixture.t() | nil
  def get(id), do: repo().get(Fixture, id)

  @doc "Create a fixture."
  @spec create(map()) :: {:ok, Fixture.t()} | {:error, Ecto.Changeset.t()}
  def create(attrs) do
    %Fixture{}
    |> Fixture.changeset(attrs)
    |> repo().insert()
  end

  @doc "Create a fixture for a subject: the subject's columns are filled in."
  @spec create(Subject.t(), map()) :: {:ok, Fixture.t()} | {:error, Ecto.Changeset.t()}
  def create(%Subject{} = subject, attrs) do
    attrs
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.merge(Map.new(Subject.columns(subject), fn {k, v} -> {to_string(k), v} end))
    |> create()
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
  @spec from_interaction(map(), keyword()) :: {:ok, Fixture.t()} | {:error, term()}
  def from_interaction(interaction, opts) when is_map(interaction) do
    create(%{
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
    })
  end

  @doc "Update a fixture's name, description, or input."
  @spec update(Fixture.t(), map()) :: {:ok, Fixture.t()} | {:error, Ecto.Changeset.t()}
  def update(%Fixture{} = fixture, attrs) do
    fixture
    |> Fixture.changeset(attrs)
    |> repo().update()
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
  @spec delete(Fixture.t(), keyword()) ::
          {:ok, Fixture.t()} | {:error, {:in_use, [TestCase.t()]} | Ecto.Changeset.t()}
  def delete(%Fixture{} = fixture, opts \\ []) do
    case {dependents(fixture), Keyword.get(opts, :retire_cases)} do
      {[], _} ->
        repo().delete(fixture)

      {cases, nil} ->
        {:error, {:in_use, cases}}

      {cases, reason} ->
        Enum.each(cases, fn test_case -> {:ok, _} = Atelier.Tests.retire(test_case, reason) end)
        repo().delete(fixture)
    end
  end

  defp repo, do: Config.repo!()
end

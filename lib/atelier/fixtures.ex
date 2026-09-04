defmodule Atelier.Fixtures do
  @moduledoc """
  Named, reusable test inputs.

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

  @doc "Fixtures for an agent, plus the unattached ones, oldest first."
  @spec list(String.t() | nil) :: [Fixture.t()]
  def list(agent_id \\ nil)

  def list(nil), do: repo().all(from(f in Fixture, order_by: [asc: f.inserted_at]))

  def list(agent_id) do
    repo().all(
      from(f in Fixture,
        where: f.agent_id == ^agent_id or is_nil(f.agent_id),
        order_by: [asc: f.inserted_at]
      )
    )
  end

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

  @doc "Delete a fixture. Runs that used it keep their frozen request."
  @spec delete(Fixture.t()) :: {:ok, Fixture.t()} | {:error, Ecto.Changeset.t()}
  def delete(%Fixture{} = fixture), do: repo().delete(fixture)

  defp repo, do: Config.repo!()
end

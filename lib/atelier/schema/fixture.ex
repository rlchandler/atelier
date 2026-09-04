defmodule Atelier.Schema.Fixture do
  @moduledoc """
  A named, reusable test input.

  `input` holds the messages to send, the context variable values to fill, and
  any tool results to stub. `source` records where it came from, and that is not
  bookkeeping: a fixture seeded from a real conversation inherits that
  conversation's privacy and retention obligations, and a copy of customer data
  sitting outside the pruner with no provenance is exactly the thing nobody
  notices until it matters.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @sources ~w(manual trace import)

  schema "atelier_fixtures" do
    field(:agent_id, :binary_id)
    field(:name, :string)
    field(:description, :string)
    field(:input, :map, default: %{})
    field(:source, :string, default: "manual")
    field(:source_ref, :map, default: %{})

    timestamps()
  end

  @doc false
  def changeset(fixture, attrs) do
    fixture
    |> cast(attrs, [:agent_id, :name, :description, :input, :source, :source_ref])
    |> validate_required([:name, :input, :source])
    |> validate_inclusion(:source, @sources)
    |> validate_messages()
    |> unique_constraint([:agent_id, :name])
  end

  # A fixture with no messages produces a request with nothing to answer, which
  # fails at the provider rather than here — so it is caught here instead.
  defp validate_messages(changeset) do
    case get_field(changeset, :input) do
      %{"messages" => [_ | _]} -> changeset
      %{messages: [_ | _]} -> changeset
      _ -> add_error(changeset, :input, "must contain at least one message")
    end
  end

  def sources, do: @sources

  @type t :: %__MODULE__{}
end

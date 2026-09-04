defmodule Atelier.Schema.MiddlewareContract do
  @moduledoc """
  What one middleware is, and what it takes — versioned like everything else.

  `locked` is the field that matters. A locked middleware cannot be left out of a
  published definition, which is how "the observability middleware must always
  run" stops being a convention somebody remembers and becomes something the
  publish gate enforces.

  `mutates_state` is documentation rather than enforcement: the library cannot
  check it, and a reviewer deciding whether to reorder a stack needs to know
  which entries rewrite what the next one sees.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @statuses ~w(awaiting_implementation ready retired)

  @type t :: %__MODULE__{}

  schema "atelier_middleware_contracts" do
    field(:name, :string)
    field(:version, :integer, default: 1)
    field(:description, :string)

    # The options it accepts, as `Atelier.Tools.Variable`s — "name, type,
    # what it is for" is the same question here as for a tool argument.
    field(:options, {:array, :map}, default: [])

    field(:status, :string, default: "awaiting_implementation")
    field(:locked, :boolean, default: false)
    field(:mutates_state, :boolean, default: false)

    field(:content_hash, :string)
    field(:changelog, :string)

    timestamps()
  end

  @castable [
    :name,
    :version,
    :description,
    :options,
    :status,
    :locked,
    :mutates_state,
    :content_hash,
    :changelog
  ]

  @doc false
  def changeset(contract, attrs) do
    contract
    |> cast(attrs, @castable)
    |> validate_required([:name, :version, :status])
    |> validate_inclusion(:status, @statuses)
    |> put_content_hash()
    |> unique_constraint([:name, :version])
  end

  defp put_content_hash(changeset) do
    contract = %{
      "name" => get_field(changeset, :name),
      "description" => get_field(changeset, :description),
      "options" => get_field(changeset, :options),
      "locked" => get_field(changeset, :locked)
    }

    put_change(changeset, :content_hash, Atelier.Definition.content_hash(contract))
  end

  @doc "Every status a contract may hold."
  def statuses, do: @statuses
end

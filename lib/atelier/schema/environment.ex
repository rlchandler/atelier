defmodule Atelier.Schema.Environment do
  @moduledoc """
  A peer we can move definitions to or from.

  The API key is encrypted at rest and never read back into a form. A key that
  can be recovered from a settings page is a key that ends up in a screenshot,
  and the only thing anyone legitimately needs to do with one after entering it
  is replace it.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec]

  @labels ~w(production staging development other)

  schema "atelier_environments" do
    field(:name, :string)
    field(:label, :string, default: "other")
    field(:base_url, :string)

    field(:api_key_encrypted, :binary)
    field(:read_only, :boolean, default: false)

    field(:format_version, :integer)
    field(:last_seen_at, :utc_datetime_usec)
    field(:active, :boolean, default: true)

    # Never persisted; the plaintext key on its way to being encrypted.
    field(:api_key, :string, virtual: true)

    timestamps()
  end

  @doc false
  def changeset(environment, attrs) do
    environment
    |> cast(attrs, [
      :name,
      :label,
      :base_url,
      :api_key,
      :read_only,
      :format_version,
      :last_seen_at,
      :active
    ])
    |> validate_required([:name, :base_url])
    |> validate_inclusion(:label, @labels)
    |> validate_url()
    |> unique_constraint(:name)
  end

  # A base URL that is not one produces a failure at request time, several
  # screens away from the field that caused it.
  defp validate_url(changeset) do
    case get_field(changeset, :base_url) do
      "http://" <> rest when rest != "" -> changeset
      "https://" <> rest when rest != "" -> changeset
      _ -> add_error(changeset, :base_url, "must start with http:// or https://")
    end
  end

  def labels, do: @labels

  @type t :: %__MODULE__{}
end

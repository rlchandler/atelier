defmodule Atelier.Schema.StoredFile do
  @moduledoc """
  A file a tool wrote somewhere this application cannot read, kept so the
  builder's screens can show it.

  The index row: which trace and run it came from, the path the tool wrote to,
  and a digest of the bytes. The bytes themselves are behind `blob_ref`, in
  whatever `Atelier.Blobs` the host configured.

  Internal. The public API is `Atelier`.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  schema "atelier_files" do
    field(:trace_id, :binary_id)
    field(:run_id, :binary_id)
    field(:path, :string)
    field(:sha256, :string)
    field(:size, :integer)
    field(:content_type, :string)
    field(:blob_ref, :string)
    field(:runner, :string)

    timestamps()
  end

  @doc false
  def changeset(file, attrs) do
    file
    |> cast(attrs, [:trace_id, :run_id, :path, :sha256, :size, :content_type, :blob_ref, :runner])
    |> validate_required([:path, :sha256, :size, :blob_ref])
    |> unique_constraint([:trace_id, :path, :sha256])
  end

  @type t :: %__MODULE__{}
end

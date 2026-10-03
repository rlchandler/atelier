defmodule Atelier.Blobs.Database do
  @moduledoc """
  `Atelier.Blobs` in the host's own database: one row per blob in
  `atelier_blobs`.

  The default, because it needs nothing configured. Fine for what tools usually
  write — Terraform, a config file, a short report. A host whose tools write
  anything large should configure object storage instead (`Atelier.Blobs`),
  because every byte here is a byte in every backup of the database.

  Internal. The public API is `Atelier`.
  """

  @behaviour Atelier.Blobs

  import Ecto.Query

  @impl true
  def put(key, content, _meta) do
    now = DateTime.utc_now()

    repo().insert_all(
      "atelier_blobs",
      [%{key: key, content: content, inserted_at: now}],
      on_conflict: :nothing,
      conflict_target: :key
    )

    {:ok, key}
  end

  @impl true
  def get(ref) do
    case repo().one(from(b in "atelier_blobs", where: b.key == ^ref, select: b.content)) do
      nil -> {:error, :not_found}
      content -> {:ok, content}
    end
  end

  @impl true
  def delete(ref) do
    repo().delete_all(from(b in "atelier_blobs", where: b.key == ^ref))
    :ok
  end

  defp repo, do: Atelier.Config.repo!()
end

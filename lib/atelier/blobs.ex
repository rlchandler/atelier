defmodule Atelier.Blobs do
  @moduledoc """
  Where the bytes of uploaded files live.

  A tool running in a runner — a sandbox with its own disk — writes files this
  application cannot read. The runner uploads them (`Atelier.Store.put_file/3`),
  and the builder's screens show the upload when the disk has nothing to say.
  `atelier_files` is the index, always in the database; this port is the bytes,
  wherever the host wants them:

      config :atelier, blobs: MyApp.TigrisBlobs

  `Atelier.Blobs.Database`, the default, keeps them in `atelier_blobs`. A host
  with object storage implements the three callbacks over it — Atelier ships no
  S3 client, the way it ships no Repo.

  Files are kept as long as traces are: `Atelier.Traces.prune/1` prunes both.

  Uploads are not redacted. A tool that writes secrets to disk has written them
  to disk, and pretending to scrub arbitrary files would be worse than saying so.
  """

  import Ecto.Query

  alias Atelier.Config
  alias Atelier.Files
  alias Atelier.Schema.StoredFile

  @doc "Keep `content` under `key`, answering the reference to read it back by."
  @callback put(key :: String.t(), content :: binary(), meta :: map()) ::
              {:ok, ref :: String.t()} | {:error, term()}

  @doc "The bytes behind a reference `put/3` gave."
  @callback get(ref :: String.t()) :: {:ok, binary()} | {:error, :not_found | term()}

  @doc "Forget a reference. Deleting one already gone is not an error."
  @callback delete(ref :: String.t()) :: :ok | {:error, term()}

  @doc "The configured implementation."
  @spec impl() :: module()
  def impl, do: Config.env(:blobs, Atelier.Blobs.Database)

  @doc "The largest file accepted, in bytes. `config :atelier, max_file_bytes:`; 10 MB by default."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: Config.env(:max_file_bytes, 10_000_000)

  @doc """
  Store a file a tool wrote, and index it.

  `meta` takes `:trace_id`, `:run_id`, `:content_type` and `:runner`. Storing the
  same bytes at the same path for the same trace twice is one file, so a retried
  upload is harmless.
  """
  @spec store(String.t(), binary(), map()) :: {:ok, StoredFile.t()} | {:error, term()}
  def store(path, content, meta) when is_binary(path) and is_binary(content) do
    if byte_size(content) > max_bytes() do
      {:error, {:too_large, byte_size(content), max_bytes()}}
    else
      sha = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

      case existing(meta[:trace_id], path, sha) do
        %StoredFile{} = file ->
          {:ok, file}

        nil ->
          with {:ok, ref} <- impl().put(sha, content, meta) do
            %StoredFile{}
            |> StoredFile.changeset(%{
              trace_id: meta[:trace_id],
              run_id: meta[:run_id],
              path: path,
              sha256: sha,
              size: byte_size(content),
              content_type: meta[:content_type],
              blob_ref: ref,
              runner: meta[:runner]
            })
            |> repo().insert()
            |> case do
              {:ok, file} -> {:ok, file}
              # Two uploads of one file racing: the other one is the answer.
              {:error, _} -> found_or_error(existing(meta[:trace_id], path, sha))
            end
          end
      end
    end
  end

  defp existing(trace_id, path, sha) do
    StoredFile
    |> where([f], f.path == ^path and f.sha256 == ^sha)
    |> where(^trace_match(trace_id))
    |> limit(1)
    |> repo().one()
  end

  defp trace_match(nil), do: dynamic([f], is_nil(f.trace_id))
  defp trace_match(id), do: dynamic([f], f.trace_id == ^id)

  defp found_or_error(nil), do: {:error, :not_stored}
  defp found_or_error(file), do: {:ok, file}

  @doc """
  The newest upload of `path` for a trace or a run (`trace_id:` or `run_id:`), or nil.
  """
  @spec find(String.t(), keyword()) :: StoredFile.t() | nil
  def find(path, scope) when is_binary(path) do
    conditions =
      Enum.reduce(scope, dynamic(false), fn
        {:trace_id, id}, acc when is_binary(id) -> dynamic([f], ^acc or f.trace_id == ^id)
        {:run_id, id}, acc when is_binary(id) -> dynamic([f], ^acc or f.run_id == ^id)
        _other, acc -> acc
      end)

    StoredFile
    |> where([f], f.path == ^path)
    |> where(^conditions)
    |> order_by([f], desc: f.inserted_at)
    |> limit(1)
    |> repo().one()
  end

  @doc """
  The file at `path` as the modal shows it: the disk when it can answer, else
  what a runner uploaded for this trace or run, else what the call wrote.

  The same view `Atelier.Files.open/2` gives, with state `:uploaded` when the
  upload is what is shown.
  """
  @spec open(String.t(), String.t() | nil, keyword()) :: Files.view()
  def open(path, captured \\ nil, scope \\ []) do
    view = Files.open(path, captured)

    with false <- view.state == :on_disk,
         %StoredFile{} = file <- find(path, scope),
         {:ok, content} <- impl().get(file.blob_ref) do
      Files.view(path, content, captured, :uploaded)
    else
      _ -> view
    end
  rescue
    # No table yet, or a blob store that is down: the disk's answer stands.
    _ -> Files.open(path, captured)
  end

  @doc "Drop files uploaded more than `days` ago, and their bytes."
  @spec prune(pos_integer()) :: non_neg_integer()
  def prune(days) do
    cutoff = DateTime.add(DateTime.utc_now(), -days * 24 * 60 * 60, :second)
    old = repo().all(from(f in StoredFile, where: f.inserted_at < ^cutoff))

    # A blob is keyed by its digest, so two files can share one; only a blob no
    # remaining file names is deleted.
    {count, _} = repo().delete_all(from(f in StoredFile, where: f.inserted_at < ^cutoff))

    blobs = impl()

    old
    |> Enum.map(& &1.blob_ref)
    |> Enum.uniq()
    |> Enum.reject(&repo().exists?(from(f in StoredFile, where: f.blob_ref == ^&1)))
    |> Enum.each(&blobs.delete/1)

    count
  end

  defp repo, do: Config.repo!()
end

defmodule Clud.Workers.VerifyHashWorker do
  @moduledoc """
  Streams large uploaded S3 objects in constant memory to verify SHA-256 integrity.
  Marks verified on match, or deletes the S3 object and revokes links on mismatch.
  """

  use Oban.Worker, queue: :verification, max_attempts: 5

  import Ecto.Query

  alias Clud.Files
  alias Clud.Files.{ShareLink, StoredFile}
  alias Clud.Repo
  alias Clud.Storage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"stored_file_id" => file_id}}) do
    case Repo.get(StoredFile, file_id) do
      nil ->
        :ok

      %StoredFile{upload_status: status} when status in ["deleted", "expired", "failed"] ->
        :ok

      %StoredFile{sha256_verified: true} ->
        :ok

      %StoredFile{} = file ->
        case Storage.stream_sha256(file.s3_key) do
          {:ok, actual_sha256, actual_bytes}
          when actual_sha256 == file.sha256 and actual_bytes == file.size_bytes ->
            {:ok, updated} =
              file
              |> StoredFile.changeset(%{upload_status: "ready", sha256_verified: true})
              |> Repo.update()

            Files.broadcast(:file_verified, %{id: updated.id, sha256_verified: true})
            :ok

          {:ok, _actual_sha256, _actual_bytes} ->
            now_sec = DateTime.truncate(DateTime.utc_now(), :second)

            from(l in ShareLink, where: l.stored_file_id == ^file.id and is_nil(l.revoked_at))
            |> Repo.update_all(set: [revoked_at: now_sec])

            file
            |> StoredFile.changeset(%{upload_status: "failed", sha256_verified: false})
            |> Repo.update()

            Storage.delete_object(file.s3_key)
            Files.broadcast(:file_verification_failed, %{id: file.id, path: file.path})
            :ok

          {:error, :not_found} ->
            file
            |> StoredFile.changeset(%{upload_status: "failed"})
            |> Repo.update()

            :ok

          {:error, reason} ->
            {:error, reason}
        end
    end
  end
end

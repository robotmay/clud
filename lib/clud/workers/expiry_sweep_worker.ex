defmodule Clud.Workers.ExpirySweepWorker do
  @moduledoc """
  Periodically expires due files (revoking links & removing S3 objects) and cleans up
  abandoned pending uploads older than 24 hours.
  """

  use Oban.Worker, queue: :cleanup, max_attempts: 3

  import Ecto.Query

  alias Clud.Files
  alias Clud.Files.{ShareLink, StoredFile}
  alias Clud.Repo
  alias Clud.Storage

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()
    now_sec = DateTime.truncate(now, :second)
    abandoned_cutoff = DateTime.add(now, -86_400, :second)

    expired_count = sweep_expired_files(now, now_sec)
    abandoned_count = sweep_abandoned_uploads(abandoned_cutoff)

    if expired_count > 0 or abandoned_count > 0 do
      Files.broadcast(:expiry_sweep, %{expired: expired_count, abandoned: abandoned_count})
    end

    :ok
  end

  defp sweep_expired_files(now, now_sec) do
    expired_files =
      Repo.all(
        from f in StoredFile,
          where:
            f.upload_status in ["ready", "verifying"] and not is_nil(f.expires_at) and
              f.expires_at <= ^now,
          limit: 200
      )

    Enum.each(expired_files, fn file ->
      if Storage.configured?() do
        Storage.delete_object(file.s3_key)
      end

      from(l in ShareLink, where: l.stored_file_id == ^file.id and is_nil(l.revoked_at))
      |> Repo.update_all(set: [revoked_at: now_sec])

      from(f in StoredFile, where: f.id == ^file.id)
      |> Repo.update_all(set: [upload_status: "expired"])
    end)

    length(expired_files)
  end

  defp sweep_abandoned_uploads(cutoff) do
    stale =
      Repo.all(
        from f in StoredFile,
          where: f.upload_status == "pending" and f.inserted_at < ^cutoff,
          limit: 200
      )

    Enum.each(stale, fn file ->
      if Storage.configured?() do
        if file.s3_upload_id do
          Storage.abort_multipart_upload(file.s3_key, file.s3_upload_id)
        else
          Storage.delete_object(file.s3_key)
        end
      end

      Repo.delete(file)
    end)

    length(stale)
  end
end

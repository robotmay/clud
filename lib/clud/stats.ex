defmodule Clud.Stats do
  @moduledoc """
  Aggregated storage, download, expiry, and recent activity metrics for the dashboard and API.
  """

  import Ecto.Query

  alias Clud.Domains.Domain
  alias Clud.Files.{DownloadEvent, Folder, FolderShareLink, ShareLink, StoredFile}
  alias Clud.Repo

  def dashboard_summary do
    now = DateTime.utc_now()
    in_24h = DateTime.add(now, 86_400, :second)
    ago_24h = DateTime.add(now, -86_400, :second)

    file_totals =
      Repo.one(
        from f in StoredFile,
          where: f.upload_status == "ready" and (is_nil(f.expires_at) or f.expires_at > ^now),
          select: %{
            total_files: count(f.id),
            total_bytes: coalesce(sum(f.size_bytes), 0),
            total_downloads: coalesce(sum(f.download_count), 0),
            total_bytes_served: coalesce(sum(f.bytes_served), 0)
          }
      )

    expiring_soon_count =
      Repo.one(
        from f in StoredFile,
          where:
            f.upload_status == "ready" and not is_nil(f.expires_at) and
              f.expires_at > ^now and f.expires_at <= ^in_24h,
          select: count(f.id)
      )

    pending_uploads_count =
      Repo.one(
        from f in StoredFile,
          where: f.upload_status in ["pending", "verifying"],
          select: count(f.id)
      )

    active_file_links_count =
      Repo.one(
        from l in ShareLink,
          join: f in StoredFile,
          on: l.stored_file_id == f.id,
          where:
            is_nil(l.revoked_at) and
              (is_nil(l.expires_at) or l.expires_at > ^now) and
              (is_nil(l.max_downloads) or l.download_count < l.max_downloads) and
              f.upload_status == "ready" and
              (is_nil(f.expires_at) or f.expires_at > ^now),
          select: count(l.id)
      )

    active_folder_links_count =
      Repo.one(
        from l in FolderShareLink,
          join: fl in Folder,
          on: l.folder_id == fl.id,
          where:
            is_nil(l.revoked_at) and
              (is_nil(l.expires_at) or l.expires_at > ^now) and
              (is_nil(l.max_downloads) or l.download_count < l.max_downloads),
          select: count(l.id)
      )

    active_links_count = active_file_links_count + active_folder_links_count

    downloads_24h =
      Repo.one(
        from e in DownloadEvent,
          where: e.inserted_at >= ^ago_24h,
          select: %{
            count: count(e.id),
            bytes: coalesce(sum(e.bytes_sent), 0)
          }
      )

    per_domain =
      Repo.all(
        from d in Domain,
          left_join: f in StoredFile,
          on:
            f.domain_id == d.id and f.upload_status == "ready" and
              (is_nil(f.expires_at) or f.expires_at > ^now),
          group_by: [d.id, d.host, d.label, d.is_primary, d.enabled],
          order_by: [desc: d.is_primary, asc: d.host],
          select: %{
            id: d.id,
            host: d.host,
            label: d.label,
            is_primary: d.is_primary,
            enabled: d.enabled,
            file_count: count(f.id),
            storage_bytes: coalesce(sum(f.size_bytes), 0),
            downloads: coalesce(sum(f.download_count), 0),
            bytes_served: coalesce(sum(f.bytes_served), 0)
          }
      )

    expiring_soon_files =
      Repo.all(
        from f in StoredFile,
          join: d in Domain,
          on: f.domain_id == d.id,
          where:
            f.upload_status == "ready" and not is_nil(f.expires_at) and
              f.expires_at > ^now and f.expires_at <= ^in_24h,
          order_by: [asc: f.expires_at],
          limit: 10,
          select: %{
            id: f.id,
            domain_id: d.id,
            domain_host: d.host,
            path: f.path,
            filename: f.filename,
            size_bytes: f.size_bytes,
            expires_at: f.expires_at
          }
      )

    recent_uploads =
      Repo.all(
        from f in StoredFile,
          join: d in Domain,
          on: f.domain_id == d.id,
          where: f.upload_status in ["ready", "verifying", "failed"],
          order_by: [desc: f.updated_at],
          limit: 12,
          select: %{
            type: "upload",
            id: f.id,
            domain_host: d.host,
            path: f.path,
            size_bytes: f.size_bytes,
            status: f.upload_status,
            sha256_verified: f.sha256_verified,
            at: f.updated_at
          }
      )

    recent_downloads =
      Repo.all(
        from e in DownloadEvent,
          join: f in StoredFile,
          on: e.stored_file_id == f.id,
          join: d in Domain,
          on: e.domain_id == d.id,
          order_by: [desc: e.inserted_at],
          limit: 12,
          select: %{
            type: "download",
            id: e.id,
            domain_host: d.host,
            path: f.path,
            size_bytes: e.bytes_sent,
            access_type: e.access_type,
            client_ip: e.client_ip,
            at: e.inserted_at
          }
      )

    recent_activity =
      (recent_uploads ++ recent_downloads)
      |> Enum.sort_by(& &1.at, {:desc, DateTime})
      |> Enum.take(15)

    %{
      total_files: file_totals.total_files,
      total_bytes: to_int(file_totals.total_bytes),
      total_downloads: to_int(file_totals.total_downloads),
      total_bytes_served: to_int(file_totals.total_bytes_served),
      downloads_24h: downloads_24h.count,
      bytes_served_24h: to_int(downloads_24h.bytes),
      active_links: active_links_count,
      expiring_soon_count: expiring_soon_count,
      pending_uploads_count: pending_uploads_count,
      per_domain:
        Enum.map(per_domain, fn d ->
          %{
            d
            | storage_bytes: to_int(d.storage_bytes),
              downloads: to_int(d.downloads),
              bytes_served: to_int(d.bytes_served)
          }
        end),
      expiring_soon_files: expiring_soon_files,
      recent_activity: recent_activity
    }
  end

  defp to_int(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int(n) when is_integer(n), do: n
  defp to_int(_), do: 0
end

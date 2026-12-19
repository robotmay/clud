defmodule CludWeb.Api.V1.JsonHelpers do
  @moduledoc false

  require Logger

  alias Clud.Accounts
  alias Clud.Domains
  alias Clud.Domains.Domain
  alias Clud.Files.PathUtil

  def resolve_target_domain(conn, explicit_host) do
    cond do
      is_binary(explicit_host) and String.trim(explicit_host) != "" ->
        case Domains.resolve_domain(explicit_host) do
          %Domain{enabled: true} = d -> {:ok, d}
          _ -> {:error, :unknown_domain}
        end

      match?(%Domain{enabled: true}, conn.assigns[:current_domain]) ->
        {:ok, conn.assigns.current_domain}

      true ->
        case Domains.get_primary_domain() do
          %Domain{} = d -> {:ok, d}
          nil -> {:error, :unknown_domain}
        end
    end
  end

  def authorize_scope(conn, scope, domain, path \\ nil) do
    case conn.assigns[:api_token] do
      nil ->
        # Authenticated admin session
        :ok

      token ->
        if Accounts.token_allows?(token, scope, domain, path) do
          :ok
        else
          {:error, :forbidden}
        end
    end
  end

  def base_url_for(conn, %Domain{host: host}) do
    if host in ["localhost", "127.0.0.1"] or conn.host in ["localhost", "127.0.0.1"] do
      scheme = if conn.scheme == :https, do: "https", else: "http"

      port_suffix =
        case {scheme, conn.port} do
          {"http", 80} -> ""
          {"https", 443} -> ""
          {_, p} when is_integer(p) -> ":#{p}"
          _ -> ""
        end

      "#{scheme}://#{conn.host}#{port_suffix}"
    else
      "https://#{host}"
    end
  end

  def serialize_file(conn, file, share_link \\ nil) do
    domain = file.domain
    base = base_url_for(conn, domain)
    encoded_path = file.path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)

    direct_url =
      if(file.is_public or (file.folder && (file.folder.is_public or file.folder.page_enabled)),
        do: "#{base}/#{encoded_path}",
        else: nil
      )

    active_link =
      share_link ||
        file.share_links
        |> List.wrap()
        |> Enum.find(&is_nil(&1.revoked_at))

    download_url =
      if active_link do
        "#{base}/d/#{active_link.token}/#{URI.encode(file.filename)}"
      else
        nil
      end

    %{
      id: file.id,
      domain: domain.host,
      path: file.path,
      filename: file.filename,
      size_bytes: file.size_bytes,
      content_type: file.content_type,
      sha256: file.sha256,
      sha256_verified: file.sha256_verified,
      upload_status: file.upload_status,
      is_public: file.is_public,
      expires_at: file.expires_at,
      download_count: file.download_count,
      bytes_served: file.bytes_served,
      download_url: download_url,
      direct_url: direct_url,
      share_link: if(active_link, do: serialize_link(conn, domain, file.filename, active_link)),
      inserted_at: file.inserted_at,
      updated_at: file.updated_at
    }
  end

  def serialize_link(conn, domain, filename, link) do
    base = base_url_for(conn, domain)

    %{
      id: link.id,
      token: link.token,
      url: "#{base}/d/#{link.token}/#{URI.encode(filename)}",
      label: link.label,
      password_protected: not is_nil(link.password_hash),
      expires_at: link.expires_at,
      max_downloads: link.max_downloads,
      download_count: link.download_count,
      revoked_at: link.revoked_at
    }
  end

  def serialize_folder(conn, domain, folder) do
    base = base_url_for(conn, domain)
    encoded_path = folder.path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)

    %{
      id: folder.id,
      name: folder.name,
      path: folder.path,
      is_public: folder.is_public,
      page_enabled: folder.page_enabled,
      app_builds: folder.app_builds,
      page_title: folder.page_title,
      page_description: folder.page_description,
      pinned_file_id: folder.pinned_file_id,
      pinned_subfolder_id: folder.pinned_subfolder_id,
      page_url: if(folder.page_enabled, do: "#{base}/#{encoded_path}", else: nil),
      latest_url: if(folder.page_enabled, do: "#{base}/#{encoded_path}/latest", else: nil)
    }
  end

  def serialize_folder_link(conn, domain, link) do
    base = base_url_for(conn, domain)

    %{
      id: link.id,
      token: link.token,
      url: "#{base}/s/#{link.token}",
      latest_url: "#{base}/s/#{link.token}/latest",
      label: link.label,
      password_protected: not is_nil(link.password_hash),
      expires_at: link.expires_at,
      max_downloads: link.max_downloads,
      download_count: link.download_count,
      revoked_at: link.revoked_at
    }
  end

  def format_error(:storage_unconfigured),
    do: {:service_unavailable, "S3 object storage is not configured yet."}

  def format_error(:unknown_domain), do: {:unprocessable_entity, "Unknown or disabled domain."}

  def format_error(:forbidden),
    do: {:forbidden, "API token is not permitted for this scope, domain, or folder."}

  def format_error(:invalid_path), do: {:unprocessable_entity, "Invalid file or folder path."}

  def format_error(:invalid_pin),
    do: {:unprocessable_entity, "Pinned file or subfolder must belong to this folder."}

  def format_error(:invalid_size), do: {:unprocessable_entity, "Invalid file size."}

  def format_error(:invalid_sha256),
    do: {:unprocessable_entity, "Valid 64-character hex SHA-256 is required."}

  def format_error(:invalid_ttl),
    do: {:unprocessable_entity, "Invalid expiry duration (use e.g. 3600, 24h, 7d, or never)."}

  def format_error(:hash_mismatch),
    do:
      {:unprocessable_entity,
       "SHA-256 verification failed: uploaded content does not match expected hash."}

  def format_error({:size_mismatch, actual, expected}),
    do:
      {:unprocessable_entity,
       "Uploaded object size #{actual} does not match expected #{expected}."}

  def format_error(:invalid_parts),
    do: {:unprocessable_entity, "Invalid multipart upload parts list."}

  def format_error(:invalid_upload_state),
    do: {:conflict, "Upload is no longer in pending state."}

  def format_error(:too_many_pending_uploads),
    do: {:too_many_requests, "Too many pending uploads in progress for this domain."}

  def format_error(:verifying),
    do: {:service_unavailable, "File integrity verification is still in progress."}

  def format_error(:not_found), do: {:not_found, "Resource not found."}
  def format_error(:folder_not_found), do: {:not_found, "Folder not found."}

  def format_error(%Ecto.Changeset{} = cs) do
    details =
      Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
        Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
          opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
        end)
      end)
      |> Enum.map_join("; ", fn {field, errs} -> "#{field}: #{Enum.join(errs, ", ")}" end)

    {:unprocessable_entity, details}
  end

  def format_error(other) do
    Logger.error("[CludWeb.Api.V1] Unhandled API error: #{inspect(other)}")
    {:unprocessable_entity, "Request could not be processed."}
  end

  def parse_bool(val, default \\ false)
  def parse_bool(val, _default) when val in [true, "true", "1", "yes"], do: true
  def parse_bool(val, _default) when val in [false, "false", "0", "no"], do: false
  def parse_bool(_, default), do: default

  def parse_ttl_param(val), do: PathUtil.parse_ttl(val)
end

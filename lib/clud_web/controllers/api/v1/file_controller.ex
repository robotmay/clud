defmodule CludWeb.Api.V1.FileController do
  use CludWeb, :controller

  alias Clud.Files
  alias Clud.Files.{PathUtil, ShareLink}
  alias Clud.Stats
  alias Clud.Storage
  alias CludWeb.Api.V1.JsonHelpers

  @stream_part_size 8_388_608

  @doc """
  One-shot streaming upload endpoint (`PUT /api/v1/files/*path`).
  Bypasses `Plug.Parsers`, streams chunks straight to S3 while computing SHA-256 in constant memory.
  """
  def stream_put(conn, %{"path" => segments}) do
    raw_path = Enum.join(segments, "/")
    domain_param = conn.params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))

    expected_sha256 =
      (List.first(get_req_header(conn, "x-content-sha256")) || conn.params["sha256"] || "")
      |> String.trim()
      |> String.downcase()

    content_type =
      List.first(get_req_header(conn, "content-type")) || "application/octet-stream"

    with true <- Storage.configured?() || {:error, :storage_unconfigured},
         {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, parsed} <- PathUtil.parse_file_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "upload", domain, parsed.path),
         true <- Regex.match?(~r/^[a-f0-9]{64}$/, expected_sha256) || {:error, :invalid_sha256} do
      file_id = Ecto.UUID.generate()
      s3_key = Storage.object_key(domain, file_id, parsed.filename)

      case stream_body_to_s3(conn, s3_key, content_type, expected_sha256) do
        {:ok, conn, size_bytes} ->
          attrs =
            %{
              file_id: file_id,
              path: parsed.path,
              s3_key: s3_key,
              size_bytes: size_bytes,
              sha256: expected_sha256,
              content_type: content_type,
              create_share_link:
                JsonHelpers.parse_bool(
                  List.first(get_req_header(conn, "x-clud-create-link")) ||
                    conn.params["create_share_link"],
                  true
                ),
              max_downloads:
                List.first(get_req_header(conn, "x-clud-max-downloads")) ||
                  conn.params["max_downloads"],
              password:
                List.first(get_req_header(conn, "x-clud-password")) || conn.params["password"],
              uploaded_by_id: conn.assigns[:api_user] && conn.assigns.api_user.id,
              api_token_id: conn.assigns[:api_token] && conn.assigns.api_token.id
            }
            |> maybe_put_public(conn)
            |> maybe_put_expires_in(conn)

          case Files.finalize_streamed_upload(domain, attrs) do
            {:ok, %{file: ready_file, share_link: link}} ->
              conn
              |> put_status(:created)
              |> json(%{file: JsonHelpers.serialize_file(conn, ready_file, link)})

            {:error, reason} ->
              {status, msg} = JsonHelpers.format_error(reason)
              conn |> put_status(status) |> json(%{error: "upload_failed", message: msg})
          end

        {:error, :hash_mismatch, conn, actual_sha256} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{
            error: "hash_mismatch",
            message:
              "SHA-256 verification failed: expected #{expected_sha256}, got #{actual_sha256}."
          })

        {:error, reason, conn} ->
          {status, msg} = JsonHelpers.format_error(reason)
          conn |> put_status(status) |> json(%{error: "stream_failed", message: msg})
      end
    else
      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: to_string(reason), message: msg})
    end
  end

  defp stream_body_to_s3(conn, s3_key, content_type, expected_sha256) do
    acc = %{
      buffer: <<>>,
      buffer_size: 0,
      part_number: 1,
      parts: [],
      s3_upload_id: nil,
      total_bytes: 0,
      sha_state: :crypto.hash_init(:sha256)
    }

    do_stream_loop(conn, s3_key, content_type, expected_sha256, acc)
  end

  defp do_stream_loop(conn, s3_key, content_type, expected_sha256, acc) do
    case Plug.Conn.read_body(conn, length: 1_048_576, read_timeout: 60_000) do
      {:more, chunk, conn} ->
        new_sha = :crypto.hash_update(acc.sha_state, chunk)
        new_total = acc.total_bytes + byte_size(chunk)
        new_buf = acc.buffer <> chunk
        new_buf_size = acc.buffer_size + byte_size(chunk)

        if new_buf_size >= @stream_part_size do
          <<part_data::binary-size(@stream_part_size), rest::binary>> = new_buf

          with {:ok, s3_uid} <- ensure_multipart_started(s3_key, content_type, acc.s3_upload_id),
               {:ok, etag} <- Storage.upload_part(s3_key, s3_uid, acc.part_number, part_data) do
            next_acc = %{
              buffer: rest,
              buffer_size: byte_size(rest),
              part_number: acc.part_number + 1,
              parts: [%{part_number: acc.part_number, etag: etag} | acc.parts],
              s3_upload_id: s3_uid,
              total_bytes: new_total,
              sha_state: new_sha
            }

            do_stream_loop(conn, s3_key, content_type, expected_sha256, next_acc)
          else
            {:error, reason} ->
              cleanup_failed_stream(s3_key, acc.s3_upload_id)
              {:error, reason, conn}
          end
        else
          next_acc = %{
            acc
            | buffer: new_buf,
              buffer_size: new_buf_size,
              total_bytes: new_total,
              sha_state: new_sha
          }

          do_stream_loop(conn, s3_key, content_type, expected_sha256, next_acc)
        end

      {:ok, chunk, conn} ->
        final_sha =
          acc.sha_state
          |> :crypto.hash_update(chunk)
          |> :crypto.hash_final()
          |> Base.encode16(case: :lower)

        total_bytes = acc.total_bytes + byte_size(chunk)
        final_buf = acc.buffer <> chunk

        if final_sha != expected_sha256 do
          cleanup_failed_stream(s3_key, acc.s3_upload_id)
          {:error, :hash_mismatch, conn, final_sha}
        else
          finish_stream_upload(conn, s3_key, content_type, final_buf, total_bytes, acc)
        end

      {:error, reason} ->
        cleanup_failed_stream(s3_key, acc.s3_upload_id)
        {:error, reason, conn}
    end
  end

  defp ensure_multipart_started(_s3_key, _content_type, s3_uid) when is_binary(s3_uid),
    do: {:ok, s3_uid}

  defp ensure_multipart_started(s3_key, content_type, nil),
    do: Storage.initiate_multipart_upload(s3_key, content_type)

  defp finish_stream_upload(conn, s3_key, content_type, final_buf, total_bytes, %{
         s3_upload_id: nil
       }) do
    case Storage.put_object(s3_key, final_buf, content_type) do
      :ok -> {:ok, conn, total_bytes}
      {:error, reason} -> {:error, reason, conn}
    end
  end

  defp finish_stream_upload(conn, s3_key, _content_type, final_buf, total_bytes, acc) do
    upload_res =
      if byte_size(final_buf) > 0 do
        with {:ok, etag} <-
               Storage.upload_part(s3_key, acc.s3_upload_id, acc.part_number, final_buf) do
          {:ok, [%{part_number: acc.part_number, etag: etag} | acc.parts]}
        end
      else
        {:ok, acc.parts}
      end

    with {:ok, all_parts} <- upload_res,
         :ok <- Storage.complete_multipart_upload(s3_key, acc.s3_upload_id, all_parts) do
      {:ok, conn, total_bytes}
    else
      {:error, reason} ->
        cleanup_failed_stream(s3_key, acc.s3_upload_id)
        {:error, reason, conn}
    end
  end

  defp cleanup_failed_stream(s3_key, nil), do: Storage.delete_object(s3_key)
  defp cleanup_failed_stream(s3_key, s3_uid), do: Storage.abort_multipart_upload(s3_key, s3_uid)

  defp maybe_put_public(attrs, conn) do
    case List.first(get_req_header(conn, "x-clud-public")) || conn.params["is_public"] do
      nil -> attrs
      val -> Map.put(attrs, :is_public, JsonHelpers.parse_bool(val, false))
    end
  end

  defp maybe_put_expires_in(attrs, conn) do
    case List.first(get_req_header(conn, "x-clud-expires-in")) || conn.params["expires_in"] do
      nil -> attrs
      val -> Map.put(attrs, :expires_in, val)
    end
  end

  ## Listing / Metadata / Deletion / Links / Stats

  def index(conn, params) do
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))
    prefix = scoped_folder_prefix(conn)

    with {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         :ok <- JsonHelpers.authorize_scope(conn, "read", domain, prefix) do
      case Files.list_folder_contents(domain, prefix) do
        {:ok, %{folders: folders, files: files}} ->
          json(conn, %{
            domain: domain.host,
            path: prefix || "",
            folders: Enum.map(folders, &JsonHelpers.serialize_folder(conn, domain, &1)),
            files: Enum.map(files, &JsonHelpers.serialize_file(conn, &1))
          })

        {:error, :folder_not_found} when is_binary(prefix) ->
          json(conn, %{
            domain: domain.host,
            path: prefix,
            folders: [],
            files: []
          })

        {:error, reason} ->
          {status, msg} = JsonHelpers.format_error(reason)
          conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
      end
    else
      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
    end
  end

  def show_or_list(conn, %{"path" => segments} = params) do
    raw_path = Enum.join(segments, "/")
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))

    with {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, %{path: clean_path}} <- PathUtil.parse_folder_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "read", domain, clean_path) do
      case clean_path && Files.get_active_file_by_path(domain, clean_path) do
        %{} = file ->
          json(conn, %{type: "file", file: JsonHelpers.serialize_file(conn, file)})

        _ ->
          case Files.list_folder_contents(domain, clean_path) do
            {:ok, %{folder: current_folder, folders: folders, files: files}} ->
              json(conn, %{
                type: "folder",
                domain: domain.host,
                path: clean_path || "",
                folder:
                  if(current_folder,
                    do: JsonHelpers.serialize_folder(conn, domain, current_folder)
                  ),
                folders: Enum.map(folders, &JsonHelpers.serialize_folder(conn, domain, &1)),
                files: Enum.map(files, &JsonHelpers.serialize_file(conn, &1))
              })

            {:error, reason} ->
              {status, msg} = JsonHelpers.format_error(reason)
              conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
          end
      end
    else
      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
    end
  end

  def delete(conn, %{"path" => segments} = params) do
    raw_path = Enum.join(segments, "/")
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))

    with {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, parsed} <- PathUtil.parse_file_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "delete", domain, parsed.path),
         %{} = file <- Files.get_active_file_by_path(domain, parsed.path) || {:error, :not_found},
         :ok <- Files.delete_file(file) do
      json(conn, %{status: "deleted", path: file.path})
    else
      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
    end
  end

  def create_link(conn, %{"id" => file_id} = params) do
    case Files.get_file(file_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      file ->
        with :ok <- JsonHelpers.authorize_scope(conn, "upload", file.domain, file.path),
             {:ok, link} <-
               Files.create_share_link(file, %{
                 created_by_id: conn.assigns[:api_user] && conn.assigns.api_user.id,
                 label: params["label"],
                 password: params["password"],
                 expires_in: params["expires_in"],
                 max_downloads: params["max_downloads"]
               }) do
          conn
          |> put_status(:created)
          |> json(%{link: JsonHelpers.serialize_link(conn, file.domain, file.filename, link)})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
        end
    end
  end

  def revoke_link(conn, %{"id" => link_id}) do
    case Files.get_share_link(link_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      %ShareLink{} = link ->
        file = Files.get_file!(link.stored_file_id)

        with :ok <- JsonHelpers.authorize_scope(conn, "delete", file.domain, file.path),
             {:ok, _} <- Files.revoke_share_link(link) do
          json(conn, %{status: "revoked"})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
        end
    end
  end

  def stats(conn, _params) do
    case conn.assigns[:api_token] do
      nil ->
        render_full_stats(conn)

      token ->
        has_read? = "read" in (token.scopes || [])

        scoped? =
          not is_nil(token.domain_id) or
            (is_binary(token.folder_prefix) and token.folder_prefix != "")

        cond do
          not has_read? ->
            {status, msg} = JsonHelpers.format_error(:forbidden)
            conn |> put_status(status) |> json(%{error: "forbidden", message: msg})

          scoped? ->
            json(conn, %{
              storage_configured: Storage.configured?(),
              scoped: true
            })

          true ->
            render_full_stats(conn)
        end
    end
  end

  defp render_full_stats(conn) do
    summary = Stats.dashboard_summary()

    json(conn, %{
      storage_configured: Storage.configured?(),
      total_files: summary.total_files,
      total_bytes: summary.total_bytes,
      total_downloads: summary.total_downloads,
      total_bytes_served: summary.total_bytes_served,
      downloads_24h: summary.downloads_24h,
      bytes_served_24h: summary.bytes_served_24h,
      active_links: summary.active_links,
      expiring_soon_count: summary.expiring_soon_count,
      pending_uploads_count: summary.pending_uploads_count,
      per_domain: summary.per_domain
    })
  end

  defp scoped_folder_prefix(conn) do
    case conn.assigns[:api_token] do
      %{folder_prefix: prefix} when is_binary(prefix) and prefix != "" -> prefix
      _ -> nil
    end
  end

  defp error_code(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp error_code(_), do: "error"
end

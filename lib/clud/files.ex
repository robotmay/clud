defmodule Clud.Files do
  @moduledoc """
  Core file, folder hierarchy, upload verification, expiry, and secure share link management.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Clud.Domains.Domain

  alias Clud.Files.{
    DownloadEvent,
    DownloadPage,
    Folder,
    FolderShareLink,
    PathUtil,
    ShareLink,
    StoredFile
  }

  alias Clud.Repo
  alias Clud.Storage
  alias Clud.Workers.{DeleteS3ObjectWorker, VerifyHashWorker}

  @pubsub_topic "clud:events"
  @single_upload_max_bytes 16_777_216
  @min_multipart_chunk 16_777_216
  @max_s3_parts 10_000
  @max_upload_bytes 5_497_558_138_880
  @default_max_pending_uploads 50

  def pubsub_topic, do: @pubsub_topic

  def subscribe do
    Phoenix.PubSub.subscribe(Clud.PubSub, @pubsub_topic)
  end

  def broadcast(event, payload) do
    Phoenix.PubSub.broadcast(Clud.PubSub, @pubsub_topic, {event, payload})
  end

  ## Folders

  def list_folder_contents(%Domain{} = domain, folder_path \\ nil) do
    with {:ok, %{path: clean_folder_path}} <- PathUtil.parse_folder_path(folder_path) do
      current_folder =
        if clean_folder_path do
          Folder
          |> preload([:domain, :parent, :folder_share_links, :pinned_file, :pinned_subfolder])
          |> Repo.get_by(domain_id: domain.id, path: clean_folder_path)
        else
          nil
        end

      if clean_folder_path != nil and is_nil(current_folder) do
        {:error, :folder_not_found}
      else
        parent_id = if current_folder, do: current_folder.id, else: nil

        folders =
          Folder
          |> where([f], f.domain_id == ^domain.id)
          |> filter_parent_id(parent_id)
          |> preload([:folder_share_links])
          |> order_by([f], asc: f.name)
          |> Repo.all()

        now = DateTime.utc_now()

        files =
          StoredFile
          |> where([f], f.domain_id == ^domain.id)
          |> where([f], f.upload_status in ["ready", "verifying"])
          |> where([f], is_nil(f.expires_at) or f.expires_at > ^now)
          |> filter_folder_id(parent_id)
          |> preload([:domain, :share_links, :folder])
          |> order_by([f], asc: f.filename)
          |> Repo.all()

        {:ok, %{folder: current_folder, folders: folders, files: files}}
      end
    end
  end

  defp filter_parent_id(query, nil), do: where(query, [f], is_nil(f.parent_id))
  defp filter_parent_id(query, id), do: where(query, [f], f.parent_id == ^id)

  defp filter_folder_id(query, nil), do: where(query, [f], is_nil(f.folder_id))
  defp filter_folder_id(query, id), do: where(query, [f], f.folder_id == ^id)

  def ensure_folder_path(%Domain{} = _domain, nil), do: {:ok, nil}
  def ensure_folder_path(%Domain{} = _domain, ""), do: {:ok, nil}

  def ensure_folder_path(%Domain{} = domain, raw_path) when is_binary(raw_path) do
    with {:ok, %{segments: segments}} <- PathUtil.parse_folder_path(raw_path) do
      do_ensure_folder_segments(domain, segments, nil, [])
    end
  end

  defp do_ensure_folder_segments(_domain, [], parent, _acc), do: {:ok, parent}

  defp do_ensure_folder_segments(domain, [segment | rest], parent, acc) do
    next_acc = acc ++ [segment]
    path = Enum.join(next_acc, "/")
    parent_id = if parent, do: parent.id, else: nil

    folder =
      case Repo.get_by(Folder, domain_id: domain.id, path: path) do
        %Folder{} = existing ->
          existing

        nil ->
          %Folder{}
          |> Folder.changeset(%{
            domain_id: domain.id,
            parent_id: parent_id,
            name: segment,
            path: path,
            is_public: if(parent, do: parent.is_public, else: domain.default_public)
          })
          |> Repo.insert(
            on_conflict: :nothing,
            conflict_target: [:domain_id, :path]
          )

          Repo.get_by!(Folder, domain_id: domain.id, path: path)
      end

    do_ensure_folder_segments(domain, rest, folder, next_acc)
  end

  def create_folder(%Domain{} = domain, raw_path, opts \\ []) do
    with {:ok, %{path: path, segments: segments}} when segments != [] <-
           PathUtil.parse_folder_path(raw_path),
         {:ok, folder} <- ensure_folder_path(domain, path) do
      is_public = Keyword.get(opts, :is_public)

      if is_boolean(is_public) do
        folder |> Folder.changeset(%{is_public: is_public}) |> Repo.update()
      else
        {:ok, folder}
      end
    else
      {:ok, %{segments: []}} -> {:error, :invalid_path}
      err -> err
    end
  end

  def toggle_folder_public(%Folder{} = folder) do
    folder
    |> Folder.changeset(%{is_public: not folder.is_public})
    |> Repo.update()
  end

  def get_folder(id) do
    Folder
    |> preload([:domain, :parent, :folder_share_links, :pinned_file, :pinned_subfolder])
    |> Repo.get(id)
  end

  def get_folder!(id) do
    Folder
    |> preload([:domain, :parent, :folder_share_links, :pinned_file, :pinned_subfolder])
    |> Repo.get!(id)
  end

  def get_folder_by_path(%Domain{} = domain, raw_path) do
    with {:ok, %{path: clean_path}} when is_binary(clean_path) <-
           PathUtil.parse_folder_path(raw_path) do
      Folder
      |> preload([:domain, :parent, :folder_share_links, :pinned_file, :pinned_subfolder])
      |> Repo.get_by(domain_id: domain.id, path: clean_path)
    else
      _ -> nil
    end
  end

  def update_folder_page(%Folder{} = folder, attrs) when is_map(attrs) do
    with {:ok, normalized} <- validate_folder_pin_attrs(folder, attrs) do
      res =
        folder
        |> Folder.page_changeset(normalized)
        |> Repo.update()

      with {:ok, updated} <- res do
        updated =
          Repo.preload(
            updated,
            [:domain, :parent, :folder_share_links, :pinned_file, :pinned_subfolder],
            force: true
          )

        broadcast(:folder_updated, %{
          id: updated.id,
          domain_id: updated.domain_id,
          path: updated.path
        })

        {:ok, updated}
      end
    end
  end

  def pin_folder_file(%Folder{} = folder, file_id) when is_binary(file_id) do
    update_folder_page(folder, %{pinned_file_id: file_id, pinned_subfolder_id: nil})
  end

  def pin_folder_subfolder(%Folder{} = folder, subfolder_id) when is_binary(subfolder_id) do
    update_folder_page(folder, %{pinned_file_id: nil, pinned_subfolder_id: subfolder_id})
  end

  def clear_folder_pin(%Folder{} = folder) do
    update_folder_page(folder, %{pinned_file_id: nil, pinned_subfolder_id: nil})
  end

  defp validate_folder_pin_attrs(folder, attrs) do
    pinned_file_id = fetch_attr(attrs, :pinned_file_id, folder.pinned_file_id)
    pinned_subfolder_id = fetch_attr(attrs, :pinned_subfolder_id, folder.pinned_subfolder_id)

    with :ok <- check_pinned_file(folder, pinned_file_id),
         :ok <- check_pinned_subfolder(folder, pinned_subfolder_id) do
      {:ok, attrs}
    end
  end

  defp fetch_attr(attrs, key, default) do
    str_key = Atom.to_string(key)

    cond do
      Map.has_key?(attrs, key) -> Map.get(attrs, key)
      Map.has_key?(attrs, str_key) -> Map.get(attrs, str_key)
      true -> default
    end
  end

  defp check_pinned_file(_folder, nil), do: :ok
  defp check_pinned_file(_folder, ""), do: :ok

  defp check_pinned_file(%Folder{} = folder, file_id) when is_binary(file_id) do
    case Repo.get(StoredFile, file_id) |> Repo.preload(:folder) do
      %StoredFile{
        domain_id: dom_id,
        upload_status: status,
        folder: %Folder{} = file_folder
      }
      when dom_id == folder.domain_id and status in ["ready", "verifying"] ->
        if file_folder.id == folder.id or file_folder.parent_id == folder.id do
          :ok
        else
          {:error, :invalid_pin}
        end

      _ ->
        {:error, :invalid_pin}
    end
  end

  defp check_pinned_file(_, _), do: {:error, :invalid_pin}

  defp check_pinned_subfolder(_folder, nil), do: :ok
  defp check_pinned_subfolder(_folder, ""), do: :ok

  defp check_pinned_subfolder(%Folder{} = folder, subfolder_id) when is_binary(subfolder_id) do
    case Repo.get(Folder, subfolder_id) do
      %Folder{domain_id: dom_id, parent_id: parent_id}
      when dom_id == folder.domain_id and parent_id == folder.id ->
        :ok

      _ ->
        {:error, :invalid_pin}
    end
  end

  defp check_pinned_subfolder(_, _), do: {:error, :invalid_pin}

  def delete_folder(%Domain{} = domain, %Folder{} = folder) do
    prefix = folder.path <> "/%"

    descendant_keys =
      Repo.all(
        from f in StoredFile,
          join: fl in Folder,
          on: f.folder_id == fl.id,
          where: f.domain_id == ^domain.id and (fl.id == ^folder.id or like(fl.path, ^prefix)),
          select: f.s3_key
      )

    res = Repo.delete(folder)

    with {:ok, _} <- res do
      Enum.each(descendant_keys, &enqueue_s3_delete/1)
      broadcast(:folder_deleted, %{domain_id: domain.id, path: folder.path})
    end

    res
  end

  ## Upload Lifecycle (Presigned Single & Multipart)

  def init_upload(%Domain{} = domain, params) do
    path_raw = Map.get(params, :path) || Map.get(params, "path")
    sha256 = Map.get(params, :sha256) || Map.get(params, "sha256")
    size_bytes = parse_int(Map.get(params, :size_bytes) || Map.get(params, "size_bytes"))

    content_type =
      Map.get(params, :content_type) || Map.get(params, "content_type") ||
        "application/octet-stream"

    with true <- Storage.configured?() || {:error, :storage_unconfigured},
         :ok <- check_pending_upload_cap(domain),
         {:ok, parsed_path} <- PathUtil.parse_file_path(path_raw),
         true <-
           (is_integer(size_bytes) and size_bytes >= 0 and size_bytes <= @max_upload_bytes) ||
             {:error, :invalid_size},
         true <- valid_sha256?(sha256) || {:error, :invalid_sha256},
         {:ok, ttl_seconds} <- parse_effective_ttl(params, domain),
         {:ok, folder} <- ensure_folder_path(domain, parsed_path.folder_path) do
      file_id = Ecto.UUID.generate()
      s3_key = Storage.object_key(domain, file_id, parsed_path.filename)
      expires_at = compute_expires_at(ttl_seconds)

      is_public =
        case Map.get(params, :is_public, Map.get(params, "is_public")) do
          val when val in [true, "true", "1"] -> true
          val when val in [false, "false", "0"] -> false
          _ -> if(folder, do: folder.is_public, else: domain.default_public)
        end

      metadata = build_upload_metadata(params)

      if size_bytes <= @single_upload_max_bytes do
        attrs = %{
          domain_id: domain.id,
          folder_id: if(folder, do: folder.id, else: nil),
          uploaded_by_id: Map.get(params, :uploaded_by_id),
          api_token_id: Map.get(params, :api_token_id),
          filename: parsed_path.filename,
          path: parsed_path.path,
          s3_key: s3_key,
          size_bytes: size_bytes,
          content_type: content_type,
          sha256: String.downcase(sha256),
          upload_status: "pending",
          is_public: is_public,
          expires_at: expires_at,
          metadata: metadata
        }

        case %StoredFile{id: file_id} |> StoredFile.changeset(attrs) |> Repo.insert() do
          {:ok, file} ->
            put_url = Storage.presign_put_object(s3_key, 3600)

            {:ok,
             %{
               upload_id: file.id,
               mode: "single",
               path: file.path,
               part_size: size_bytes,
               total_parts: 1,
               put_url: put_url,
               parts: [%{part_number: 1, url: put_url}]
             }}

          {:error, changeset} ->
            {:error, changeset}
        end
      else
        part_size = compute_part_size(size_bytes)
        total_parts = div(size_bytes + part_size - 1, part_size)

        with {:ok, s3_upload_id} <- Storage.initiate_multipart_upload(s3_key, content_type) do
          attrs = %{
            domain_id: domain.id,
            folder_id: if(folder, do: folder.id, else: nil),
            uploaded_by_id: Map.get(params, :uploaded_by_id),
            api_token_id: Map.get(params, :api_token_id),
            filename: parsed_path.filename,
            path: parsed_path.path,
            s3_key: s3_key,
            size_bytes: size_bytes,
            content_type: content_type,
            sha256: String.downcase(sha256),
            upload_status: "pending",
            s3_upload_id: s3_upload_id,
            is_public: is_public,
            expires_at: expires_at,
            metadata: metadata
          }

          case %StoredFile{id: file_id} |> StoredFile.changeset(attrs) |> Repo.insert() do
            {:ok, file} ->
              initial_end = min(total_parts, 100)

              parts =
                for n <- 1..initial_end do
                  %{
                    part_number: n,
                    url: Storage.presign_upload_part(s3_key, s3_upload_id, n, 3600)
                  }
                end

              {:ok,
               %{
                 upload_id: file.id,
                 mode: "multipart",
                 path: file.path,
                 part_size: part_size,
                 total_parts: total_parts,
                 parts: parts
               }}

            {:error, changeset} ->
              Storage.abort_multipart_upload(s3_key, s3_upload_id)
              {:error, changeset}
          end
        end
      end
    end
  end

  def sign_upload_parts(upload_id, part_numbers) when is_list(part_numbers) do
    case Repo.get(StoredFile, upload_id) do
      %StoredFile{upload_status: "pending", s3_upload_id: s3_uid} = file when is_binary(s3_uid) ->
        clean_nums =
          part_numbers
          |> Enum.map(&parse_int/1)
          |> Enum.filter(&(is_integer(&1) and &1 in 1..@max_s3_parts))
          |> Enum.uniq()
          |> Enum.take(100)

        parts =
          Enum.map(clean_nums, fn n ->
            %{part_number: n, url: Storage.presign_upload_part(file.s3_key, s3_uid, n, 3600)}
          end)

        {:ok, parts}

      %StoredFile{} ->
        {:error, :invalid_upload_state}

      nil ->
        {:error, :not_found}
    end
  end

  def complete_upload(upload_id, params \\ %{}) do
    case Repo.get(StoredFile, upload_id) |> Repo.preload(:domain) do
      nil ->
        {:error, :not_found}

      %StoredFile{upload_status: status} when status != "pending" ->
        {:error, :invalid_upload_state}

      %StoredFile{} = file ->
        with :ok <- maybe_complete_s3_multipart(file, params),
             :ok <- verify_s3_object_size(file),
             {:ok, verified_now?} <- verify_sha256_if_eligible(file) do
          finalize_ready_file(file, verified_now?)
        else
          {:error, :hash_mismatch} = err ->
            mark_failed_and_delete(file)
            err

          {:error, {:size_mismatch, _, _}} = err ->
            mark_failed_and_delete(file)
            err

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp maybe_complete_s3_multipart(%StoredFile{s3_upload_id: nil}, _params), do: :ok

  defp maybe_complete_s3_multipart(%StoredFile{s3_key: key, s3_upload_id: s3_uid}, params) do
    parts = Map.get(params, :parts) || Map.get(params, "parts") || []
    Storage.complete_multipart_upload(key, s3_uid, parts)
  end

  defp verify_s3_object_size(%StoredFile{s3_key: key, size_bytes: expected}) do
    case Storage.object_content_length(key) do
      {:ok, ^expected} -> :ok
      {:ok, nil} -> :ok
      {:ok, actual} -> {:error, {:size_mismatch, actual, expected}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp verify_sha256_if_eligible(%StoredFile{size_bytes: size, s3_key: key, sha256: expected}) do
    sync_max = Application.get_env(:clud, :sync_verify_max_bytes, 67_108_864)

    if size <= sync_max do
      case Storage.stream_sha256(key) do
        {:ok, ^expected, ^size} ->
          {:ok, true}

        {:ok, actual, _actual_size} when actual != expected ->
          {:error, :hash_mismatch}

        {:ok, _actual, actual_size} ->
          {:error, {:size_mismatch, actual_size, size}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:ok, false}
    end
  end

  defp finalize_ready_file(%StoredFile{} = file, verified_now?) do
    txn_result =
      Repo.transaction(fn ->
        old_files =
          Repo.all(
            from f in StoredFile,
              where:
                f.domain_id == ^file.domain_id and f.path == ^file.path and
                  f.id != ^file.id and f.upload_status in ["ready", "verifying"]
          )

        for old <- old_files do
          from(f in StoredFile, where: f.id == ^old.id)
          |> Repo.update_all(set: [upload_status: "deleted"])
        end

        target_status = if(verified_now?, do: "ready", else: "verifying")
        clean_metadata = Map.drop(file.metadata || %{}, ["link_password", "link_password_hash"])

        {:ok, ready_file} =
          file
          |> StoredFile.changeset(%{
            upload_status: target_status,
            sha256_verified: verified_now?,
            metadata: clean_metadata
          })
          |> Repo.update()

        if old_files != [] do
          old_ids = Enum.map(old_files, & &1.id)

          from(fl in Folder, where: fl.pinned_file_id in ^old_ids)
          |> Repo.update_all(set: [pinned_file_id: ready_file.id])
        end

        share_link = maybe_create_initial_share_link(file, ready_file)

        {ready_file, share_link, Enum.map(old_files, & &1.s3_key)}
      end)

    case txn_result do
      {:ok, {ready_file, share_link, old_s3_keys}} ->
        Enum.each(old_s3_keys, &enqueue_s3_delete/1)

        if not verified_now? do
          %{stored_file_id: ready_file.id}
          |> VerifyHashWorker.new()
          |> Oban.insert()
        end

        ready_file = Repo.preload(ready_file, [:domain, :folder, :share_links], force: true)

        broadcast(:file_uploaded, %{
          id: ready_file.id,
          domain: ready_file.domain.host,
          path: ready_file.path,
          size_bytes: ready_file.size_bytes,
          sha256_verified: ready_file.sha256_verified
        })

        {:ok, %{file: ready_file, share_link: share_link}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_create_initial_share_link(%StoredFile{metadata: meta}, %StoredFile{} = ready_file) do
    create? = Map.get(meta || %{}, "create_share_link", true)

    if create? in [true, "true", "1"] do
      {:ok, link} =
        create_share_link(ready_file, %{
          created_by_id: ready_file.uploaded_by_id,
          max_downloads: Map.get(meta || %{}, "max_downloads"),
          password_hash: Map.get(meta || %{}, "link_password_hash"),
          label: Map.get(meta || %{}, "link_label"),
          expires_at: ready_file.expires_at
        })

      link
    else
      nil
    end
  end

  defp mark_failed_and_delete(%StoredFile{} = file) do
    file
    |> StoredFile.changeset(%{upload_status: "failed"})
    |> Repo.update()

    enqueue_s3_delete(file.s3_key)
    :ok
  end

  def abort_upload(upload_id) do
    case Repo.get(StoredFile, upload_id) do
      nil ->
        {:error, :not_found}

      %StoredFile{upload_status: "pending"} = file ->
        if file.s3_upload_id do
          Storage.abort_multipart_upload(file.s3_key, file.s3_upload_id)
        else
          Storage.delete_object(file.s3_key)
        end

        Repo.delete(file)
        :ok

      %StoredFile{} ->
        {:error, :invalid_upload_state}
    end
  end

  @doc """
  Finalizes a file that was already streamed to S3 and SHA-256 verified inline
  (used by `PUT /api/v1/files/*path`).
  """
  def finalize_streamed_upload(%Domain{} = domain, attrs) do
    with {:ok, parsed_path} <- PathUtil.parse_file_path(attrs.path),
         {:ok, ttl_seconds} <- parse_effective_ttl(attrs, domain),
         {:ok, folder} <- ensure_folder_path(domain, parsed_path.folder_path) do
      expires_at = compute_expires_at(ttl_seconds)

      is_public =
        case Map.get(attrs, :is_public) do
          val when is_boolean(val) -> val
          _ -> if(folder, do: folder.is_public, else: domain.default_public)
        end

      file_attrs = %{
        domain_id: domain.id,
        folder_id: if(folder, do: folder.id, else: nil),
        uploaded_by_id: Map.get(attrs, :uploaded_by_id),
        api_token_id: Map.get(attrs, :api_token_id),
        filename: parsed_path.filename,
        path: parsed_path.path,
        s3_key: attrs.s3_key,
        size_bytes: attrs.size_bytes,
        content_type: Map.get(attrs, :content_type) || "application/octet-stream",
        sha256: String.downcase(attrs.sha256),
        sha256_verified: true,
        upload_status: "pending",
        is_public: is_public,
        expires_at: expires_at,
        metadata: build_upload_metadata(attrs)
      }

      case %StoredFile{id: attrs.file_id} |> StoredFile.changeset(file_attrs) |> Repo.insert() do
        {:ok, file} ->
          finalize_ready_file(file, true)

        {:error, changeset} ->
          Storage.delete_object(attrs.s3_key)
          {:error, changeset}
      end
    end
  end

  ## Querying & Managing Files

  def get_file(id) do
    StoredFile
    |> preload([:domain, :folder, :share_links])
    |> Repo.get(id)
  end

  def get_file!(id) do
    StoredFile
    |> preload([:domain, :folder, :share_links])
    |> Repo.get!(id)
  end

  def get_active_file_by_path(%Domain{} = domain, raw_path) do
    with {:ok, %{path: clean_path}} <- PathUtil.parse_file_path(raw_path) do
      now = DateTime.utc_now()

      from(f in StoredFile,
        where:
          f.domain_id == ^domain.id and f.path == ^clean_path and
            f.upload_status in ["ready", "verifying"] and
            (is_nil(f.expires_at) or f.expires_at > ^now),
        preload: [:domain, :share_links, folder: :parent],
        limit: 1
      )
      |> Repo.one()
    else
      _ -> nil
    end
  end

  def toggle_file_public(%StoredFile{} = file) do
    res =
      file
      |> StoredFile.changeset(%{is_public: not file.is_public})
      |> Repo.update()

    with {:ok, updated} <- res do
      broadcast(:file_updated, %{id: updated.id})
    end

    res
  end

  def update_file_expiry(%StoredFile{} = file, ttl_input) do
    case PathUtil.parse_ttl(ttl_input) do
      {:ok, ttl_seconds} ->
        expires_at = compute_expires_at(ttl_seconds)

        res =
          file
          |> StoredFile.changeset(%{expires_at: expires_at})
          |> Repo.update()

        with {:ok, updated} <- res do
          broadcast(:file_updated, %{id: updated.id})
        end

        res

      {:error, _} = err ->
        err
    end
  end

  def delete_file(%StoredFile{} = file) do
    s3_key = file.s3_key

    res =
      Repo.transaction(fn ->
        from(l in ShareLink, where: l.stored_file_id == ^file.id and is_nil(l.revoked_at))
        |> Repo.update_all(set: [revoked_at: DateTime.truncate(DateTime.utc_now(), :second)])

        from(fl in Folder, where: fl.pinned_file_id == ^file.id)
        |> Repo.update_all(set: [pinned_file_id: nil])

        from(f in StoredFile, where: f.id == ^file.id)
        |> Repo.update_all(set: [upload_status: "deleted"])

        :ok
      end)

    with {:ok, :ok} <- res do
      enqueue_s3_delete(s3_key)
      broadcast(:file_deleted, %{id: file.id, path: file.path})
      :ok
    end
  end

  ## Share Links & Downloads

  def create_share_link(%StoredFile{} = file, attrs \\ %{}) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    expires_at =
      case Map.get(attrs, :expires_at) || Map.get(attrs, "expires_at") do
        %DateTime{} = dt ->
          dt

        _ ->
          case PathUtil.parse_ttl(Map.get(attrs, :expires_in) || Map.get(attrs, "expires_in")) do
            {:ok, nil} -> nil
            {:ok, secs} -> compute_expires_at(secs)
            _ -> nil
          end
      end

    link_attrs = %{
      stored_file_id: file.id,
      created_by_id: Map.get(attrs, :created_by_id),
      token: token,
      label: Map.get(attrs, :label) || Map.get(attrs, "label"),
      password: Map.get(attrs, :password) || Map.get(attrs, "password"),
      password_hash: Map.get(attrs, :password_hash) || Map.get(attrs, "password_hash"),
      expires_at: expires_at,
      max_downloads: parse_int(Map.get(attrs, :max_downloads) || Map.get(attrs, "max_downloads"))
    }

    res = %ShareLink{} |> ShareLink.changeset(link_attrs) |> Repo.insert()

    with {:ok, link} <- res do
      broadcast(:share_link_created, %{id: link.id, stored_file_id: file.id})
    end

    res
  end

  def get_share_link(id), do: Repo.get(ShareLink, id)

  def get_share_link_by_token(token) when is_binary(token) do
    ShareLink
    |> preload(stored_file: [:domain, :folder])
    |> Repo.get_by(token: token)
  end

  def revoke_share_link(%ShareLink{} = link) do
    res =
      link
      |> Ecto.Changeset.change(revoked_at: DateTime.truncate(DateTime.utc_now(), :second))
      |> Repo.update()

    with {:ok, updated} <- res do
      broadcast(:share_link_revoked, %{id: updated.id})
    end

    res
  end

  def resolve_share_download(token, opts \\ []) when is_binary(token) do
    now = DateTime.utc_now()
    password = Keyword.get(opts, :password)
    inline? = Keyword.get(opts, :inline, false)
    req_meta = Keyword.get(opts, :request_meta, %{})
    domain = Keyword.get(opts, :domain)

    case get_share_link_by_token(token) do
      nil ->
        {:error, :not_found}

      %ShareLink{revoked_at: revoked} when not is_nil(revoked) ->
        {:error, :revoked}

      %ShareLink{stored_file: %StoredFile{domain_id: file_domain_id}}
      when not is_nil(domain) and file_domain_id != domain.id ->
        {:error, :not_found}

      %ShareLink{expires_at: exp} = link when not is_nil(exp) ->
        if DateTime.compare(exp, now) != :gt,
          do: {:error, :expired},
          else: check_file_and_password(link, password, inline?, req_meta, now)

      %ShareLink{} = link ->
        check_file_and_password(link, password, inline?, req_meta, now)
    end
  end

  defp check_file_and_password(%ShareLink{stored_file: nil}, _, _, _, _), do: {:error, :not_found}

  defp check_file_and_password(
         %ShareLink{stored_file: file} = link,
         password,
         inline?,
         req_meta,
         now
       ) do
    cond do
      file.upload_status == "verifying" ->
        {:error, :verifying}

      file.upload_status != "ready" ->
        {:error, :not_found}

      file.expires_at != nil and DateTime.compare(file.expires_at, now) != :gt ->
        {:error, :expired}

      link.max_downloads != nil and link.download_count >= link.max_downloads ->
        {:error, :limit_reached}

      link.password_hash != nil and is_nil(password) ->
        {:error, :password_required, link}

      link.password_hash != nil and not ShareLink.valid_password?(link, password) ->
        {:error, :invalid_password, link}

      true ->
        increment_and_presign_share(link, file, inline?, req_meta, now)
    end
  end

  defp increment_and_presign_share(link, file, inline?, req_meta, now) do
    now_sec = DateTime.truncate(now, :second)

    {updated_count, _} =
      from(l in ShareLink,
        where:
          l.id == ^link.id and is_nil(l.revoked_at) and
            (is_nil(l.max_downloads) or l.download_count < l.max_downloads)
      )
      |> Repo.update_all(inc: [download_count: 1], set: [last_used_at: now_sec])

    if updated_count == 1 do
      record_download(file, link.id, "share_link", req_meta, now_sec)

      url =
        Storage.presign_get(file.s3_key,
          expires_in: 300,
          download_filename: file.filename,
          content_type: file.content_type,
          inline: inline?
        )

      {:ok, url, file}
    else
      {:error, :limit_reached}
    end
  end

  def resolve_public_download(%Domain{} = domain, raw_path, opts \\ []) do
    inline? = Keyword.get(opts, :inline, false)
    req_meta = Keyword.get(opts, :request_meta, %{})

    case get_active_file_by_path(domain, raw_path) do
      %StoredFile{upload_status: "verifying"} = file ->
        if file_publicly_accessible?(file), do: {:error, :verifying}, else: {:error, :not_found}

      %StoredFile{upload_status: "ready"} = file ->
        if file_publicly_accessible?(file) do
          now_sec = DateTime.truncate(DateTime.utc_now(), :second)
          record_download(file, nil, "direct_public", req_meta, now_sec)

          url =
            Storage.presign_get(file.s3_key,
              expires_in: 300,
              download_filename: file.filename,
              content_type: file.content_type,
              inline: inline?
            )

          {:ok, url, file}
        else
          {:error, :not_found}
        end

      _ ->
        {:error, :not_found}
    end
  end

  defp file_publicly_accessible?(%StoredFile{is_public: true}), do: true

  defp file_publicly_accessible?(%StoredFile{folder: %Folder{} = folder}) do
    folder.is_public or folder.page_enabled or
      (folder.parent != nil and folder.parent.page_enabled)
  end

  defp file_publicly_accessible?(_), do: false

  ## Folder Download Pages & Folder Share Links

  def resolve_public_folder_page(%Domain{} = domain, raw_path) do
    case get_folder_by_path(domain, raw_path) do
      %Folder{page_enabled: true} = folder ->
        {:ok, DownloadPage.build_page_data(folder)}

      _ ->
        {:error, :not_found}
    end
  end

  def resolve_public_folder_latest(%Domain{} = domain, raw_folder_path, opts \\ []) do
    inline? = Keyword.get(opts, :inline, false)
    req_meta = Keyword.get(opts, :request_meta, %{})
    match = Keyword.get(opts, :match)
    platform = Keyword.get(opts, :platform)
    arch = Keyword.get(opts, :arch)
    ext = Keyword.get(opts, :ext)

    with {:ok, page_data} <- resolve_public_folder_page(domain, raw_folder_path),
         {:ok, file} <-
           DownloadPage.resolve_latest_file(page_data,
             match: match,
             platform: platform,
             arch: arch,
             ext: ext
           ) do
      now_sec = DateTime.truncate(DateTime.utc_now(), :second)
      record_download(file, nil, "folder_page_latest", req_meta, now_sec)

      url =
        Storage.presign_get(file.s3_key,
          expires_in: 300,
          download_filename: file.filename,
          content_type: file.content_type,
          inline: inline?
        )

      {:ok, url, file}
    end
  end

  def create_folder_share_link(%Folder{} = folder, attrs \\ %{}) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    expires_at =
      case Map.get(attrs, :expires_at) || Map.get(attrs, "expires_at") do
        %DateTime{} = dt ->
          dt

        _ ->
          case PathUtil.parse_ttl(Map.get(attrs, :expires_in) || Map.get(attrs, "expires_in")) do
            {:ok, nil} -> nil
            {:ok, secs} -> compute_expires_at(secs)
            _ -> nil
          end
      end

    link_attrs = %{
      folder_id: folder.id,
      created_by_id: Map.get(attrs, :created_by_id),
      token: token,
      label: Map.get(attrs, :label) || Map.get(attrs, "label"),
      password: Map.get(attrs, :password) || Map.get(attrs, "password"),
      password_hash: Map.get(attrs, :password_hash) || Map.get(attrs, "password_hash"),
      expires_at: expires_at,
      max_downloads: parse_int(Map.get(attrs, :max_downloads) || Map.get(attrs, "max_downloads"))
    }

    res = %FolderShareLink{} |> FolderShareLink.changeset(link_attrs) |> Repo.insert()

    with {:ok, link} <- res do
      broadcast(:folder_share_link_created, %{id: link.id, folder_id: folder.id})
    end

    res
  end

  def get_folder_share_link(id), do: Repo.get(FolderShareLink, id)

  def get_folder_share_link_by_token(token) when is_binary(token) do
    FolderShareLink
    |> preload(folder: [:domain, :parent])
    |> Repo.get_by(token: token)
  end

  def revoke_folder_share_link(%FolderShareLink{} = link) do
    res =
      link
      |> Ecto.Changeset.change(revoked_at: DateTime.truncate(DateTime.utc_now(), :second))
      |> Repo.update()

    with {:ok, updated} <- res do
      broadcast(:folder_share_link_revoked, %{id: updated.id, folder_id: updated.folder_id})
    end

    res
  end

  def verify_folder_share_link(token, opts \\ []) when is_binary(token) do
    now = DateTime.utc_now()
    password = Keyword.get(opts, :password)
    unlocked_fp = Keyword.get(opts, :unlocked_fingerprint)
    domain = Keyword.get(opts, :domain)

    case get_folder_share_link_by_token(token) do
      nil ->
        {:error, :not_found}

      %FolderShareLink{revoked_at: revoked} when not is_nil(revoked) ->
        {:error, :revoked}

      %FolderShareLink{folder: nil} ->
        {:error, :not_found}

      %FolderShareLink{folder: %Folder{domain_id: folder_domain_id}}
      when not is_nil(domain) and folder_domain_id != domain.id ->
        {:error, :not_found}

      %FolderShareLink{expires_at: exp} = link when not is_nil(exp) ->
        if DateTime.compare(exp, now) != :gt do
          {:error, :expired}
        else
          check_folder_link_quota_and_password(link, password, unlocked_fp)
        end

      %FolderShareLink{} = link ->
        check_folder_link_quota_and_password(link, password, unlocked_fp)
    end
  end

  defp check_folder_link_quota_and_password(%FolderShareLink{} = link, password, unlocked_fp) do
    unlocked_by_session? =
      is_binary(link.password_hash) and
        is_binary(unlocked_fp) and
        Plug.Crypto.secure_compare(unlocked_fp, FolderShareLink.session_fingerprint(link))

    cond do
      link.max_downloads != nil and link.download_count >= link.max_downloads ->
        {:error, :limit_reached}

      link.password_hash != nil and unlocked_by_session? ->
        {:ok, link}

      link.password_hash != nil and is_nil(password) ->
        {:error, :password_required, link}

      link.password_hash != nil and not FolderShareLink.valid_password?(link, password) ->
        {:error, :invalid_password, link}

      true ->
        {:ok, link}
    end
  end

  def resolve_folder_share_page(token, opts \\ []) when is_binary(token) do
    with {:ok, link} <- verify_folder_share_link(token, opts) do
      {:ok, link, DownloadPage.build_page_data(link.folder)}
    end
  end

  def resolve_folder_share_file_download(token, file_id, opts \\ [])
      when is_binary(token) and is_binary(file_id) do
    inline? = Keyword.get(opts, :inline, false)
    req_meta = Keyword.get(opts, :request_meta, %{})
    now = DateTime.utc_now()

    with {:ok, link} <- verify_folder_share_link(token, opts),
         %StoredFile{} = file <- load_contained_folder_file(link.folder, file_id, now) do
      increment_and_presign_folder_share(link, file, inline?, req_meta, now)
    else
      {:error, _} = err -> err
      {:error, _, _} = err -> err
      nil -> {:error, :not_found}
    end
  end

  def resolve_folder_share_latest_download(token, opts \\ []) when is_binary(token) do
    inline? = Keyword.get(opts, :inline, false)
    req_meta = Keyword.get(opts, :request_meta, %{})
    match = Keyword.get(opts, :match)
    platform = Keyword.get(opts, :platform)
    arch = Keyword.get(opts, :arch)
    ext = Keyword.get(opts, :ext)
    now = DateTime.utc_now()

    with {:ok, link} <- verify_folder_share_link(token, opts),
         page_data = DownloadPage.build_page_data(link.folder),
         {:ok, file} <-
           DownloadPage.resolve_latest_file(page_data,
             match: match,
             platform: platform,
             arch: arch,
             ext: ext
           ) do
      increment_and_presign_folder_share(link, file, inline?, req_meta, now)
    end
  end

  defp load_contained_folder_file(%Folder{} = folder, file_id, now) do
    case Ecto.UUID.cast(file_id) do
      {:ok, uuid} ->
        case Repo.get(StoredFile, uuid) |> Repo.preload(:folder) do
          %StoredFile{
            domain_id: dom_id,
            folder: %Folder{} = file_folder,
            expires_at: exp,
            upload_status: status
          } = file
          when dom_id == folder.domain_id ->
            in_scope? = file_folder.id == folder.id or file_folder.parent_id == folder.id
            active_exp? = is_nil(exp) or DateTime.compare(exp, now) == :gt

            cond do
              not in_scope? -> nil
              not active_exp? -> {:error, :expired}
              status == "verifying" -> {:error, :verifying}
              status != "ready" -> nil
              true -> file
            end

          _ ->
            nil
        end

      :error ->
        nil
    end
  end

  defp increment_and_presign_folder_share(link, file, inline?, req_meta, now) do
    now_sec = DateTime.truncate(now, :second)

    {updated_count, _} =
      from(l in FolderShareLink,
        where:
          l.id == ^link.id and is_nil(l.revoked_at) and
            (is_nil(l.max_downloads) or l.download_count < l.max_downloads)
      )
      |> Repo.update_all(inc: [download_count: 1], set: [last_used_at: now_sec])

    if updated_count == 1 do
      record_download(file, nil, "folder_share_link", req_meta, now_sec, link.id)

      url =
        Storage.presign_get(file.s3_key,
          expires_in: 300,
          download_filename: file.filename,
          content_type: file.content_type,
          inline: inline?
        )

      {:ok, url, file}
    else
      {:error, :limit_reached}
    end
  end

  def admin_download_url(%StoredFile{} = file, opts \\ []) do
    inline? = Keyword.get(opts, :inline, false)

    Storage.presign_get(file.s3_key,
      expires_in: 300,
      download_filename: file.filename,
      content_type: file.content_type,
      inline: inline?
    )
  end

  defp record_download(
         %StoredFile{} = file,
         share_link_id,
         access_type,
         req_meta,
         now_sec,
         folder_share_link_id \\ nil
       ) do
    from(f in StoredFile, where: f.id == ^file.id)
    |> Repo.update_all(
      inc: [download_count: 1, bytes_served: file.size_bytes],
      set: [last_downloaded_at: now_sec]
    )

    %DownloadEvent{
      stored_file_id: file.id,
      share_link_id: share_link_id,
      folder_share_link_id: folder_share_link_id,
      domain_id: file.domain_id,
      bytes_sent: file.size_bytes,
      access_type: access_type,
      client_ip: Map.get(req_meta, :client_ip),
      user_agent: truncate(Map.get(req_meta, :user_agent), 250),
      referer: truncate(Map.get(req_meta, :referer), 250)
    }
    |> Repo.insert()

    broadcast(:file_downloaded, %{
      id: file.id,
      path: file.path,
      bytes: file.size_bytes,
      access_type: access_type
    })
  end

  ## Helpers

  defp check_pending_upload_cap(%Domain{} = domain) do
    cap = Application.get_env(:clud, :max_pending_uploads, @default_max_pending_uploads)

    pending_count =
      Repo.one(
        from f in StoredFile,
          where: f.domain_id == ^domain.id and f.upload_status == "pending",
          select: count(f.id)
      )

    if pending_count >= cap, do: {:error, :too_many_pending_uploads}, else: :ok
  end

  defp build_upload_metadata(params) do
    raw_password = Map.get(params, :password) || Map.get(params, "password")

    password_hash =
      if is_binary(raw_password) and String.trim(raw_password) != "" do
        Bcrypt.hash_pwd_salt(raw_password)
      else
        nil
      end

    %{
      "create_share_link" =>
        Map.get(params, :create_share_link, Map.get(params, "create_share_link", true)),
      "max_downloads" =>
        parse_int(Map.get(params, :max_downloads) || Map.get(params, "max_downloads")),
      "link_password_hash" => password_hash,
      "link_label" => Map.get(params, :link_label) || Map.get(params, "link_label")
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  defp enqueue_s3_delete(s3_key) when is_binary(s3_key) do
    %{s3_key: s3_key}
    |> DeleteS3ObjectWorker.new()
    |> Oban.insert()
  end

  defp parse_effective_ttl(params, domain) do
    raw = Map.get(params, :expires_in, Map.get(params, "expires_in"))

    cond do
      raw == nil and not Map.has_key?(params, :expires_in) and
          not Map.has_key?(params, "expires_in") ->
        {:ok, domain.default_ttl_seconds}

      raw == nil ->
        {:ok, nil}

      true ->
        PathUtil.parse_ttl(raw)
    end
  end

  defp compute_expires_at(nil), do: nil

  defp compute_expires_at(seconds) when is_integer(seconds) and seconds > 0 do
    DateTime.utc_now()
    |> DateTime.add(seconds, :second)
    |> DateTime.truncate(:second)
  end

  defp compute_part_size(size_bytes) do
    needed = div(size_bytes + @max_s3_parts - 1, @max_s3_parts)
    max(@min_multipart_chunk, needed)
  end

  defp valid_sha256?(val) when is_binary(val) do
    Regex.match?(~r/^[a-fA-F0-9]{64}$/, String.trim(val))
  end

  defp valid_sha256?(_), do: false

  defp parse_int(nil), do: nil
  defp parse_int(""), do: nil
  defp parse_int(n) when is_integer(n), do: n

  defp parse_int(s) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp truncate(nil, _), do: nil
  defp truncate(str, max), do: str |> to_string() |> String.slice(0, max)
end

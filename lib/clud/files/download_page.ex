defmodule Clud.Files.DownloadPage do
  @moduledoc """
  Assembles folder-backed download page models and resolves the latest file
  (supporting both flat versioned files and multi-asset release subfolders).
  """

  import Ecto.Query, warn: false

  alias Clud.Files.{Folder, StoredFile}
  alias Clud.Repo

  @doc """
  Builds the complete download page view model for a `%Folder{}`.
  """
  def build_page_data(%Folder{} = folder) do
    folder = Repo.preload(folder, :domain)
    now = DateTime.utc_now()

    direct_files =
      Repo.all(
        from f in StoredFile,
          where:
            f.domain_id == ^folder.domain_id and f.folder_id == ^folder.id and
              f.upload_status == "ready" and (is_nil(f.expires_at) or f.expires_at > ^now),
          order_by: [desc: f.inserted_at, desc: f.filename]
      )

    child_folders =
      Repo.all(
        from fl in Folder,
          where: fl.domain_id == ^folder.domain_id and fl.parent_id == ^folder.id,
          order_by: [desc: fl.name]
      )

    child_ids = Enum.map(child_folders, & &1.id)

    child_files_by_folder =
      if child_ids == [] do
        %{}
      else
        Repo.all(
          from f in StoredFile,
            where:
              f.domain_id == ^folder.domain_id and f.folder_id in ^child_ids and
                f.upload_status == "ready" and (is_nil(f.expires_at) or f.expires_at > ^now),
            order_by: [desc: f.inserted_at, desc: f.filename]
        )
        |> Enum.group_by(& &1.folder_id)
      end

    release_subfolders =
      child_folders
      |> Enum.reduce([], fn child, acc ->
        case Map.get(child_files_by_folder, child.id, []) do
          [] ->
            acc

          [newest | _] = files ->
            [build_release_entry(child, files, newest.inserted_at) | acc]
        end
      end)
      |> Enum.sort(&sort_releases_desc/2)

    all_folder_ids = [folder.id | child_ids]

    has_verifying? =
      Repo.exists?(
        from f in StoredFile,
          where:
            f.domain_id == ^folder.domain_id and f.folder_id in ^all_folder_ids and
              f.upload_status == "verifying" and (is_nil(f.expires_at) or f.expires_at > ^now)
      )

    all_active_files =
      (direct_files ++ Enum.flat_map(release_subfolders, & &1.files))
      |> Enum.sort(&sort_files_desc/2)

    {mode, featured, other_files, previous_releases, loose_files} =
      resolve_mode_and_featured(folder, direct_files, release_subfolders, all_active_files)

    last_updated_at =
      case all_active_files do
        [newest | _] -> newest.inserted_at
        [] -> nil
      end

    %{
      folder: folder,
      domain: folder.domain,
      title: folder.page_title || folder.name,
      description: folder.page_description,
      mode: mode,
      featured: featured,
      other_files: other_files,
      previous_releases: previous_releases,
      loose_files: loose_files,
      all_active_files: all_active_files,
      total_files: length(all_active_files),
      last_updated_at: last_updated_at,
      has_verifying?: has_verifying?
    }
  end

  @doc """
  Resolves the latest file to serve for `/latest` (or `?match=<substring>`).
  """
  def resolve_latest_file(page_data, opts \\ []) do
    match = opts |> Keyword.get(:match) |> normalize_match()

    if is_nil(match) do
      case page_data.featured do
        {:file, file, _pinned?} -> {:ok, file}
        {:release, %{files: [newest | _]}, _pinned?} -> {:ok, newest}
        _ -> empty_latest_error(page_data)
      end
    else
      featured_pool =
        case page_data.featured do
          {:file, file, _pinned?} -> [file]
          {:release, rel, _pinned?} -> rel.files
          _ -> []
        end

      case Enum.find(featured_pool, &filename_matches?(&1, match)) ||
             Enum.find(page_data.all_active_files, &filename_matches?(&1, match)) do
        %StoredFile{} = file -> {:ok, file}
        nil -> empty_latest_error(page_data)
      end
    end
  end

  defp resolve_mode_and_featured(folder, direct_files, release_subfolders, all_active_files) do
    pinned_file =
      if folder.pinned_file_id do
        Enum.find(all_active_files, &(&1.id == folder.pinned_file_id))
      end

    pinned_release =
      if is_nil(pinned_file) and folder.pinned_subfolder_id do
        Enum.find(release_subfolders, &(&1.folder.id == folder.pinned_subfolder_id))
      end

    cond do
      pinned_file != nil ->
        other_files = Enum.reject(direct_files, &(&1.id == pinned_file.id))
        previous_releases = reject_file_from_releases(release_subfolders, pinned_file.id)
        {:flat, {:file, pinned_file, true}, other_files, previous_releases, []}

      pinned_release != nil ->
        previous_releases =
          Enum.reject(release_subfolders, &(&1.folder.id == pinned_release.folder.id))

        {:releases, {:release, pinned_release, true}, [], previous_releases, direct_files}

      release_subfolders != [] and
          (direct_files == [] or
             DateTime.compare(
               hd(release_subfolders).latest_uploaded_at,
               hd(direct_files).inserted_at
             ) in [:gt, :eq]) ->
        [latest_rel | older_rels] = release_subfolders
        {:releases, {:release, latest_rel, false}, [], older_rels, direct_files}

      direct_files != [] ->
        [latest_file | older_files] = direct_files
        {:flat, {:file, latest_file, false}, older_files, release_subfolders, []}

      true ->
        {:empty, nil, [], [], []}
    end
  end

  defp build_release_entry(folder, files, latest_uploaded_at) do
    %{
      folder: folder,
      files: files,
      latest_uploaded_at: latest_uploaded_at,
      file_count: length(files),
      total_size_bytes: Enum.reduce(files, 0, &(&1.size_bytes + &2))
    }
  end

  defp reject_file_from_releases(releases, file_id) do
    Enum.reduce(releases, [], fn rel, acc ->
      case Enum.reject(rel.files, &(&1.id == file_id)) do
        [] ->
          acc

        [newest | _] = remaining ->
          [build_release_entry(rel.folder, remaining, newest.inserted_at) | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp sort_releases_desc(a, b) do
    case DateTime.compare(a.latest_uploaded_at, b.latest_uploaded_at) do
      :gt -> true
      :lt -> false
      :eq -> a.folder.name >= b.folder.name
    end
  end

  defp sort_files_desc(a, b) do
    case DateTime.compare(a.inserted_at, b.inserted_at) do
      :gt -> true
      :lt -> false
      :eq -> a.filename >= b.filename
    end
  end

  defp empty_latest_error(%{all_active_files: [], has_verifying?: true}), do: {:error, :verifying}
  defp empty_latest_error(_), do: {:error, :not_found}

  defp normalize_match(nil), do: nil

  defp normalize_match(str) when is_binary(str) do
    trimmed = String.trim(str)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_match(_), do: nil

  defp filename_matches?(%StoredFile{filename: filename}, match) do
    String.contains?(String.downcase(filename), String.downcase(match))
  end
end

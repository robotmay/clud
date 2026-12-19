defmodule Clud.Files.DownloadPage do
  @moduledoc """
  Assembles folder-backed download page models and resolves the latest file
  (supporting flat versioned files, multi-asset release subfolders, and app builds mode).
  """

  import Ecto.Query, warn: false

  alias Clud.Files.{AppBuildParser, Folder, StoredFile}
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

    all_folder_ids = [folder.id | child_ids]

    has_verifying? =
      Repo.exists?(
        from f in StoredFile,
          where:
            f.domain_id == ^folder.domain_id and f.folder_id in ^all_folder_ids and
              f.upload_status == "verifying" and (is_nil(f.expires_at) or f.expires_at > ^now)
      )

    if folder.app_builds do
      build_app_builds_page_data(
        folder,
        direct_files,
        child_folders,
        child_files_by_folder,
        has_verifying?
      )
    else
      build_standard_page_data(
        folder,
        direct_files,
        child_folders,
        child_files_by_folder,
        has_verifying?
      )
    end
  end

  defp build_standard_page_data(
         folder,
         direct_files,
         child_folders,
         child_files_by_folder,
         has_verifying?
       ) do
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
      app_builds?: false,
      featured: featured,
      app_releases: [],
      latest_stable_key: nil,
      other_files: other_files,
      previous_releases: previous_releases,
      loose_files: loose_files,
      all_active_files: all_active_files,
      total_files: length(all_active_files),
      last_updated_at: last_updated_at,
      has_verifying?: has_verifying?
    }
  end

  defp build_app_builds_page_data(
         folder,
         direct_files,
         child_folders,
         child_files_by_folder,
         has_verifying?
       ) do
    subfolder_files =
      child_folders
      |> Enum.flat_map(&Map.get(child_files_by_folder, &1.id, []))

    all_active_files =
      (direct_files ++ subfolder_files)
      |> Enum.sort(&sort_files_desc/2)

    last_updated_at =
      case all_active_files do
        [newest | _] -> newest.inserted_at
        [] -> nil
      end

    if all_active_files == [] do
      %{
        folder: folder,
        domain: folder.domain,
        title: folder.page_title || folder.name,
        description: folder.page_description,
        mode: :empty,
        app_builds?: true,
        featured: nil,
        app_releases: [],
        latest_stable_key: nil,
        other_files: [],
        previous_releases: [],
        loose_files: [],
        all_active_files: [],
        total_files: 0,
        last_updated_at: nil,
        has_verifying?: has_verifying?
      }
    else
      subfolder_groups =
        child_folders
        |> Enum.reduce([], fn child, acc ->
          case Map.get(child_files_by_folder, child.id, []) do
            [] ->
              acc

            files ->
              items =
                Enum.map(files, fn file ->
                  %{
                    file: file,
                    parsed: AppBuildParser.parse_file(file, folder_name: child.name),
                    pinned?: file.id == folder.pinned_file_id
                  }
                end)

              [build_subfolder_app_release(child, items) | acc]
          end
        end)

      direct_items =
        Enum.map(direct_files, fn file ->
          %{
            file: file,
            parsed: AppBuildParser.parse_file(file),
            pinned?: file.id == folder.pinned_file_id
          }
        end)

      has_versioned_groups? =
        Enum.any?(subfolder_groups, &(&1.version != nil or &1.build != nil)) or
          Enum.any?(direct_items, &(&1.parsed.version != nil or &1.parsed.build != nil))

      {unversioned_direct_aux, grouped_direct_items} =
        Enum.split_with(direct_items, fn item ->
          item.parsed.auxiliary? and is_nil(item.parsed.version) and is_nil(item.parsed.build)
        end)

      direct_groups =
        grouped_direct_items
        |> Enum.group_by(fn item -> {item.parsed.version, item.parsed.build} end)
        |> Enum.map(fn {{ver, bld}, items} ->
          build_direct_app_release(ver, bld, items, has_versioned_groups?)
        end)

      all_groups = subfolder_groups ++ direct_groups

      all_groups =
        cond do
          unversioned_direct_aux == [] ->
            all_groups

          all_groups == [] ->
            [build_direct_app_release(nil, nil, unversioned_direct_aux, false)]

          true ->
            sorted = Enum.sort(all_groups, &sort_app_releases_desc/2)
            [top | rest] = sorted
            [attach_auxiliary_items(top, unversioned_direct_aux) | rest]
        end

      sorted_releases = Enum.sort(all_groups, &sort_app_releases_desc/2)

      {featured_release, older_releases, pinned?} =
        pick_featured_app_release(folder, sorted_releases)

      latest_stable_key =
        if featured_release.channel != :stable do
          case Enum.find(older_releases, &(&1.channel == :stable)) do
            %{key: key} -> key
            nil -> nil
          end
        else
          nil
        end

      %{
        folder: folder,
        domain: folder.domain,
        title: folder.page_title || folder.name,
        description: folder.page_description,
        mode: :app_builds,
        app_builds?: true,
        featured: {:app_release, featured_release, pinned?},
        app_releases: older_releases,
        latest_stable_key: latest_stable_key,
        other_files: [],
        previous_releases: [],
        loose_files: [],
        all_active_files: all_active_files,
        total_files: length(all_active_files),
        last_updated_at: last_updated_at,
        has_verifying?: has_verifying?
      }
    end
  end

  @doc """
  Resolves the latest file to serve for `/latest` (or `?match=<substring>`,
  `?platform=`, `?arch=`, `?ext=`).
  """
  def resolve_latest_file(page_data, opts \\ []) do
    match = opts |> Keyword.get(:match) |> normalize_match()
    platform = opts |> Keyword.get(:platform) |> AppBuildParser.normalize_platform()
    arch = opts |> Keyword.get(:arch) |> AppBuildParser.normalize_arch()
    ext = opts |> Keyword.get(:ext) |> AppBuildParser.normalize_ext()

    has_filters? =
      not is_nil(match) or not is_nil(platform) or not is_nil(arch) or not is_nil(ext)

    case page_data.mode do
      :app_builds ->
        resolve_app_builds_latest(page_data, has_filters?, match, platform, arch, ext)

      _ ->
        resolve_standard_latest(page_data, has_filters?, match, platform, arch, ext)
    end
  end

  defp resolve_app_builds_latest(page_data, false, _match, _platform, _arch, _ext) do
    case page_data.featured do
      {:app_release, rel, _pinned?} ->
        pinned_item =
          Enum.find(rel.builds ++ rel.auxiliary_files, & &1.pinned?)

        cond do
          pinned_item != nil -> {:ok, pinned_item.file}
          rel.builds != [] -> {:ok, hd(rel.builds).file}
          rel.auxiliary_files != [] -> {:ok, hd(rel.auxiliary_files).file}
          true -> empty_latest_error(page_data)
        end

      _ ->
        empty_latest_error(page_data)
    end
  end

  defp resolve_app_builds_latest(page_data, true, match, platform, arch, ext) do
    releases =
      case page_data.featured do
        {:app_release, rel, _pinned?} -> [rel | page_data.app_releases]
        _ -> page_data.app_releases
      end

    found =
      Enum.find_value(releases, fn rel ->
        find_matching_item(rel.builds, match, platform, arch, ext) ||
          find_matching_item(rel.auxiliary_files, match, platform, arch, ext)
      end)

    case found do
      %{file: %StoredFile{} = file} -> {:ok, file}
      nil -> empty_latest_error(page_data)
    end
  end

  defp resolve_standard_latest(page_data, false, _match, _platform, _arch, _ext) do
    case page_data.featured do
      {:file, file, _pinned?} -> {:ok, file}
      {:release, %{files: [newest | _]}, _pinned?} -> {:ok, newest}
      _ -> empty_latest_error(page_data)
    end
  end

  defp resolve_standard_latest(page_data, true, match, platform, arch, ext) do
    featured_pool =
      case page_data.featured do
        {:file, file, _pinned?} -> [file]
        {:release, rel, _pinned?} -> rel.files
        _ -> []
      end
      |> Enum.map(&%{file: &1, parsed: AppBuildParser.parse_file(&1)})

    all_pool =
      page_data.all_active_files
      |> Enum.map(&%{file: &1, parsed: AppBuildParser.parse_file(&1)})

    case find_matching_item(featured_pool, match, platform, arch, ext) ||
           find_matching_item(all_pool, match, platform, arch, ext) do
      %{file: %StoredFile{} = file} -> {:ok, file}
      nil -> empty_latest_error(page_data)
    end
  end

  defp find_matching_item(items, match, platform, arch, ext) do
    Enum.find(items, &item_matches?(&1, match, platform, arch, ext)) ||
      if arch in [:arm64, :x86_64] do
        Enum.find(items, fn item ->
          item.parsed.arch == :universal and item_matches?(item, match, platform, nil, ext)
        end)
      end
  end

  defp item_matches?(%{file: file, parsed: parsed}, match, platform, arch, ext) do
    (is_nil(match) or filename_matches?(file, match)) and
      (is_nil(platform) or parsed.platform == platform) and
      (is_nil(arch) or parsed.arch == arch) and
      (is_nil(ext) or parsed.ext == ext)
  end

  defp build_subfolder_app_release(child, items) do
    folder_ver = AppBuildParser.parse_folder_name(child.name)

    fallback_source =
      items
      |> Enum.reject(& &1.parsed.auxiliary?)
      |> case do
        [] -> items
        non_aux -> non_aux
      end
      |> Enum.max_by(
        fn item ->
          {item.parsed.version_core != nil, item.parsed.version_core || [],
           item.parsed.build || "", DateTime.to_unix(item.file.inserted_at, :microsecond)}
        end,
        fn -> nil end
      )

    {version, version_core, prerelease, channel, build} =
      if folder_ver.version do
        build_num = folder_ver.build || (fallback_source && fallback_source.parsed.build)

        {folder_ver.version, folder_ver.version_core, folder_ver.prerelease, folder_ver.channel,
         build_num}
      else
        case fallback_source do
          %{parsed: p} ->
            {p.version, p.version_core, p.prerelease,
             if(p.channel != :stable, do: p.channel, else: folder_ver.channel),
             folder_ver.build || p.build}

          nil ->
            {nil, nil, nil, folder_ver.channel, folder_ver.build}
        end
      end

    display_version =
      cond do
        is_binary(version) -> "v#{version}"
        is_binary(build) -> "Build #{build}"
        true -> child.name
      end

    finalize_app_release(%{
      key: "subfolder:#{child.id}",
      folder: child,
      display_version: display_version,
      version: version,
      version_core: version_core,
      prerelease: prerelease,
      channel: channel,
      build: build,
      items: items
    })
  end

  defp build_direct_app_release(version, build, items, has_versioned_groups?) do
    primary =
      Enum.find(items, &(not &1.parsed.auxiliary?)) || hd(items)

    display_version =
      cond do
        is_binary(version) -> "v#{version}"
        is_binary(build) -> "Build #{build}"
        has_versioned_groups? -> "Other Builds"
        true -> "Downloads"
      end

    finalize_app_release(%{
      key: "direct:#{version || ""}:#{build || ""}",
      folder: nil,
      display_version: display_version,
      version: version,
      version_core: primary.parsed.version_core,
      prerelease: primary.parsed.prerelease,
      channel: primary.parsed.channel,
      build: build,
      items: items
    })
  end

  defp finalize_app_release(%{items: items} = rel) do
    {aux_items, build_items} = Enum.split_with(items, & &1.parsed.auxiliary?)

    sorted_builds = Enum.sort(build_items, &sort_app_build_items/2)
    sorted_aux = Enum.sort_by(aux_items, & &1.file.filename)

    platform_groups =
      sorted_builds
      |> Enum.group_by(& &1.parsed.platform)
      |> Enum.map(fn {platform, group_items} ->
        %{
          platform: platform,
          label: AppBuildParser.platform_label(platform),
          items: group_items
        }
      end)
      |> Enum.sort_by(&AppBuildParser.platform_rank(&1.platform))

    platforms =
      platform_groups
      |> Enum.map(& &1.platform)
      |> Enum.reject(&is_nil/1)

    latest_uploaded_at =
      items
      |> Enum.map(& &1.file.inserted_at)
      |> Enum.max(DateTime, fn -> nil end)

    total_size_bytes = Enum.reduce(items, 0, &(&1.file.size_bytes + &2))

    rel
    |> Map.delete(:items)
    |> Map.merge(%{
      builds: sorted_builds,
      auxiliary_files: sorted_aux,
      platform_groups: platform_groups,
      platforms: platforms,
      files: Enum.map(sorted_builds ++ sorted_aux, & &1.file),
      file_count: length(items),
      build_count: length(sorted_builds),
      total_size_bytes: total_size_bytes,
      latest_uploaded_at: latest_uploaded_at
    })
  end

  defp attach_auxiliary_items(rel, aux_items) do
    sorted_aux = Enum.sort_by(rel.auxiliary_files ++ aux_items, & &1.file.filename)

    latest_uploaded_at =
      [rel.latest_uploaded_at | Enum.map(aux_items, & &1.file.inserted_at)]
      |> Enum.reject(&is_nil/1)
      |> Enum.max(DateTime, fn -> nil end)

    added_size = Enum.reduce(aux_items, 0, &(&1.file.size_bytes + &2))

    %{
      rel
      | auxiliary_files: sorted_aux,
        files: Enum.map(rel.builds ++ sorted_aux, & &1.file),
        file_count: rel.file_count + length(aux_items),
        total_size_bytes: rel.total_size_bytes + added_size,
        latest_uploaded_at: latest_uploaded_at
    }
  end

  defp sort_app_build_items(a, b) do
    a_key = {
      if(a.pinned?, do: 0, else: 1),
      AppBuildParser.platform_rank(a.parsed.platform),
      AppBuildParser.arch_rank(a.parsed.arch),
      AppBuildParser.format_rank(a.parsed.ext),
      String.downcase(a.file.filename)
    }

    b_key = {
      if(b.pinned?, do: 0, else: 1),
      AppBuildParser.platform_rank(b.parsed.platform),
      AppBuildParser.arch_rank(b.parsed.arch),
      AppBuildParser.format_rank(b.parsed.ext),
      String.downcase(b.file.filename)
    }

    a_key <= b_key
  end

  defp sort_app_releases_desc(a, b) do
    case AppBuildParser.compare_releases(a, b) do
      :gt -> true
      :lt -> false
      :eq -> a.display_version >= b.display_version
    end
  end

  defp pick_featured_app_release(folder, [first | rest] = releases) do
    pinned_rel =
      cond do
        folder.pinned_subfolder_id ->
          Enum.find(releases, &(&1.folder && &1.folder.id == folder.pinned_subfolder_id))

        folder.pinned_file_id ->
          Enum.find(releases, fn rel ->
            Enum.any?(rel.builds ++ rel.auxiliary_files, &(&1.file.id == folder.pinned_file_id))
          end)

        true ->
          nil
      end

    case pinned_rel do
      nil ->
        {first, rest, false}

      rel ->
        {rel, Enum.reject(releases, &(&1.key == rel.key)), true}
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

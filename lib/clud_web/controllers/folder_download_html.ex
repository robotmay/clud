defmodule CludWeb.FolderDownloadHTML do
  use CludWeb, :html

  import CludWeb.FormatHelpers
  alias Clud.Files.AppBuildParser

  embed_templates "folder_download_html/*"

  def file_download_href(file, nil) do
    encoded_path = file.path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)
    "/#{encoded_path}"
  end

  def file_download_href(file, share_link) do
    "/s/#{share_link.token}/file/#{file.id}/#{URI.encode(file.filename)}"
  end

  def latest_download_href(page, nil) do
    encoded_path = page.folder.path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)
    "/#{encoded_path}/latest"
  end

  def latest_download_href(_page, share_link) do
    "/s/#{share_link.token}/latest"
  end

  def latest_full_url(base_url, page, share_link) do
    base_url <> latest_download_href(page, share_link)
  end

  def page_full_url(base_url, page, nil) do
    encoded_path = page.folder.path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)
    base_url <> "/#{encoded_path}"
  end

  def page_full_url(base_url, _page, share_link) do
    base_url <> "/s/#{share_link.token}"
  end

  def build_latest_url(base_url, page, share_link, parsed) do
    params =
      [
        {"platform", parsed.platform && Atom.to_string(parsed.platform)},
        {"arch", parsed.arch && Atom.to_string(parsed.arch)},
        {"ext", parsed.ext}
      ]
      |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

    if params == [] do
      nil
    else
      latest_full_url(base_url, page, share_link) <> "?" <> URI.encode_query(params)
    end
  end

  def ordered_platform_groups(platform_groups, nil), do: platform_groups

  def ordered_platform_groups(platform_groups, visitor_platform) do
    case Enum.split_with(platform_groups, &(&1.platform == visitor_platform)) do
      {[], _} -> platform_groups
      {matching, rest} -> matching ++ rest
    end
  end

  def build_primary_label(parsed, filename, in_platform_group? \\ true) do
    arch_lbl = AppBuildParser.arch_label(parsed.arch, parsed.platform)

    plat_lbl =
      if(not in_platform_group? and parsed.platform,
        do: AppBuildParser.platform_label(parsed.platform),
        else: nil
      )

    fmt_lbl = parsed.format

    parts =
      [plat_lbl, arch_lbl, fmt_lbl]
      |> Enum.reject(&is_nil/1)

    case parts do
      [] -> filename
      _ -> Enum.join(parts, " · ")
    end
  end

  def channel_badge_classes(:beta), do: "bg-violet-500/15 border-violet-500/30 text-violet-300"
  def channel_badge_classes(:rc), do: "bg-indigo-500/15 border-indigo-500/30 text-indigo-300"
  def channel_badge_classes(:alpha), do: "bg-rose-500/15 border-rose-500/30 text-rose-300"
  def channel_badge_classes(:nightly), do: "bg-amber-500/15 border-amber-500/30 text-amber-300"

  def channel_badge_classes(:prerelease),
    do: "bg-fuchsia-500/15 border-fuchsia-500/30 text-fuchsia-300"

  def channel_badge_classes(_), do: "bg-slate-800 border-slate-700 text-slate-300"

  def format_upload_date(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
  end

  def format_upload_date(_), do: "-"
end

defmodule CludWeb.FolderDownloadHTML do
  use CludWeb, :html

  import CludWeb.FormatHelpers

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

  def format_upload_date(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")
  end

  def format_upload_date(_), do: "-"
end

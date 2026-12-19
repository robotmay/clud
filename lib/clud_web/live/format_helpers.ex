defmodule CludWeb.FormatHelpers do
  @moduledoc """
  Human-friendly formatting helpers for sizes, dates, expiry countdowns, and URLs.
  """

  def format_bytes(nil), do: "0 B"
  def format_bytes(0), do: "0 B"

  def format_bytes(bytes) when is_integer(bytes) and bytes > 0 do
    units = ["B", "KiB", "MiB", "GiB", "TiB"]
    exp = min(trunc(:math.log(bytes) / :math.log(1024)), length(units) - 1)
    value = bytes / :math.pow(1024, exp)

    if exp == 0 do
      "#{bytes} B"
    else
      "#{:erlang.float_to_binary(value, decimals: 1)} #{Enum.at(units, exp)}"
    end
  end

  def format_bytes(_), do: "0 B"

  def format_expiry(nil), do: "Never"

  def format_expiry(%DateTime{} = expires_at) do
    diff = DateTime.diff(expires_at, DateTime.utc_now(), :second)

    cond do
      diff <= 0 -> "Expired"
      diff < 60 -> "#{diff}s"
      diff < 3600 -> "#{div(diff, 60)}m"
      diff < 86_400 -> "#{div(diff, 3600)}h #{rem(div(diff, 60), 60)}m"
      true -> "#{div(diff, 86_400)}d #{rem(div(diff, 3600), 24)}h"
    end
  end

  def format_relative(nil), do: "-"

  def format_relative(%DateTime{} = dt) do
    diff = DateTime.diff(DateTime.utc_now(), dt, :second)

    cond do
      diff < 5 -> "just now"
      diff < 60 -> "#{diff}s ago"
      diff < 3600 -> "#{div(diff, 60)}m ago"
      diff < 86_400 -> "#{div(diff, 3600)}h ago"
      true -> Calendar.strftime(dt, "%Y-%m-%d %H:%M")
    end
  end

  def format_ttl_seconds(nil), do: "Never"
  def format_ttl_seconds(s) when rem(s, 604_800) == 0, do: "#{div(s, 604_800)}w"
  def format_ttl_seconds(s) when rem(s, 86_400) == 0, do: "#{div(s, 86_400)}d"
  def format_ttl_seconds(s) when rem(s, 3600) == 0, do: "#{div(s, 3600)}h"
  def format_ttl_seconds(s) when rem(s, 60) == 0, do: "#{div(s, 60)}m"
  def format_ttl_seconds(s), do: "#{s}s"

  def share_url(domain_host, token, filename) do
    scheme = if domain_host in ["localhost", "127.0.0.1"], do: "http", else: "https"
    "#{scheme}://#{domain_host}/d/#{token}/#{URI.encode(filename)}"
  end

  def direct_url(domain_host, path) do
    scheme = if domain_host in ["localhost", "127.0.0.1"], do: "http", else: "https"
    encoded = path |> String.split("/") |> Enum.map_join("/", &URI.encode/1)
    "#{scheme}://#{domain_host}/#{encoded}"
  end

  def folder_page_url(domain_host, path), do: direct_url(domain_host, path)

  def folder_latest_url(domain_host, path), do: "#{direct_url(domain_host, path)}/latest"

  def folder_share_url(domain_host, token) do
    scheme = if domain_host in ["localhost", "127.0.0.1"], do: "http", else: "https"
    "#{scheme}://#{domain_host}/s/#{token}"
  end

  def folder_share_latest_url(domain_host, token) do
    "#{folder_share_url(domain_host, token)}/latest"
  end
end

defmodule CludWeb.FolderDownloadController do
  use CludWeb, :controller

  alias Clud.Files
  alias Clud.Files.{AppBuildParser, FolderShareLink}
  alias CludWeb.Api.V1.JsonHelpers
  alias CludWeb.{ClientIP, RateLimiter}

  def render_public_page(conn, page_data) do
    conn
    |> put_view(html: CludWeb.FolderDownloadHTML)
    |> render(:show,
      page_title: page_data.title,
      page: page_data,
      share_link: nil,
      domain: page_data.domain,
      base_url: JsonHelpers.base_url_for(conn, page_data.domain),
      visitor_platform: visitor_platform(conn)
    )
  end

  def show_share(conn, %{"token" => token}) do
    domain = conn.assigns[:current_domain]
    unlocked_fp = get_session(conn, unlock_session_key(token))

    case Files.resolve_folder_share_page(token,
           domain: domain,
           unlocked_fingerprint: unlocked_fp
         ) do
      {:ok, link, page_data} ->
        conn
        |> render(:show,
          page_title: page_data.title,
          page: page_data,
          share_link: link,
          domain: page_data.domain,
          base_url: JsonHelpers.base_url_for(conn, page_data.domain),
          visitor_platform: visitor_platform(conn)
        )

      other ->
        handle_share_error(conn, other)
    end
  end

  def unlock_share(conn, %{"token" => token}) do
    password = Map.get(conn.body_params, "password")
    domain = conn.assigns[:current_domain]
    ip = ClientIP.get(conn)

    pair_check = RateLimiter.check({:folder_share_unlock, ip, token}, 10, 300)
    ip_check = RateLimiter.check({:folder_share_unlock_ip, ip}, 30, 300)

    case {pair_check, ip_check} do
      {{:deny, _}, _} ->
        render_rate_limited(conn, false)

      {_, {:deny, ip_count}} ->
        render_rate_limited(conn, ip_count > 30)

      _ ->
        case Files.verify_folder_share_link(token, domain: domain, password: password) do
          {:ok, link} ->
            conn
            |> put_session(unlock_session_key(token), FolderShareLink.session_fingerprint(link))
            |> redirect(to: ~p"/s/#{token}")

          other ->
            handle_share_error(conn, other)
        end
    end
  end

  def download_share_latest(conn, %{"token" => token} = params) do
    domain = conn.assigns[:current_domain]
    inline? = params["inline"] in ["1", "true"]
    unlocked_fp = get_session(conn, unlock_session_key(token))

    Files.resolve_folder_share_latest_download(token,
      domain: domain,
      unlocked_fingerprint: unlocked_fp,
      match: params["match"],
      platform: params["platform"],
      arch: params["arch"],
      ext: params["ext"],
      inline: inline?,
      request_meta: request_meta(conn)
    )
    |> handle_download_result(conn, token)
  end

  def download_share_file(conn, %{"token" => token, "file_id" => file_id} = params) do
    domain = conn.assigns[:current_domain]
    inline? = params["inline"] in ["1", "true"]
    unlocked_fp = get_session(conn, unlock_session_key(token))

    Files.resolve_folder_share_file_download(token, file_id,
      domain: domain,
      unlocked_fingerprint: unlocked_fp,
      inline: inline?,
      request_meta: request_meta(conn)
    )
    |> handle_download_result(conn, token)
  end

  defp handle_download_result({:ok, presigned_url, _file}, conn, _token) do
    redirect(conn, external: presigned_url)
  end

  defp handle_download_result({:error, :password_required, _link}, conn, token) do
    redirect(conn, to: ~p"/s/#{token}")
  end

  defp handle_download_result(other, conn, _token) do
    handle_share_error(conn, other)
  end

  defp handle_share_error(conn, {:error, :password_required, link}) do
    conn
    |> put_status(:ok)
    |> render(:password, link: link, error: nil)
  end

  defp handle_share_error(conn, {:error, :invalid_password, link}) do
    conn
    |> put_status(:unauthorized)
    |> render(:password, link: link, error: "Incorrect password.")
  end

  defp handle_share_error(conn, {:error, :verifying}) do
    conn
    |> put_resp_header("retry-after", "5")
    |> put_status(:service_unavailable)
    |> put_view(html: CludWeb.DownloadHTML)
    |> render(:unavailable,
      title: "Verification in Progress",
      message:
        "This file is currently completing SHA-256 integrity verification. Please retry in a few seconds."
    )
  end

  defp handle_share_error(conn, {:error, :expired}) do
    conn
    |> put_status(:gone)
    |> put_view(html: CludWeb.DownloadHTML)
    |> render(:unavailable,
      title: "Link Expired",
      message: "This download page link has expired and is no longer available."
    )
  end

  defp handle_share_error(conn, {:error, :limit_reached}) do
    conn
    |> put_status(:gone)
    |> put_view(html: CludWeb.DownloadHTML)
    |> render(:unavailable,
      title: "Download Limit Reached",
      message: "This download page link has reached its maximum allowed number of downloads."
    )
  end

  defp handle_share_error(conn, _other) do
    conn
    |> put_status(:not_found)
    |> put_view(html: CludWeb.DownloadHTML)
    |> render(:unavailable,
      title: "Page Not Found",
      message: "This download page link is invalid, revoked, or no longer exists."
    )
  end

  defp render_rate_limited(conn, taint?) do
    conn =
      if taint?,
        do: put_resp_header(conn, "x-edge-taint", "clud_link_password_bruteforce"),
        else: conn

    conn
    |> put_resp_header("retry-after", "300")
    |> put_status(:too_many_requests)
    |> put_view(html: CludWeb.DownloadHTML)
    |> render(:unavailable,
      title: "Too Many Attempts",
      message: "Too many password attempts. Please wait a few minutes before trying again."
    )
  end

  defp unlock_session_key(token), do: "folder_share_unlock:#{token}"

  defp visitor_platform(conn) do
    ua = get_req_header(conn, "user-agent") |> List.first()
    ch = get_req_header(conn, "sec-ch-ua-platform") |> List.first()
    AppBuildParser.detect_visitor_platform(ua, ch)
  end

  defp request_meta(conn) do
    %{
      client_ip: ClientIP.get(conn),
      user_agent: get_req_header(conn, "user-agent") |> List.first(),
      referer: get_req_header(conn, "referer") |> List.first()
    }
  end
end

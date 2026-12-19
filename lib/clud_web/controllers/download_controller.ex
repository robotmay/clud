defmodule CludWeb.DownloadController do
  use CludWeb, :controller

  alias Clud.Files
  alias CludWeb.{ClientIP, RateLimiter}

  def show(conn, %{"token" => token} = params) do
    inline? = params["inline"] in ["1", "true"]
    domain = conn.assigns[:current_domain]

    Files.resolve_share_download(token,
      domain: domain,
      inline: inline?,
      request_meta: request_meta(conn)
    )
    |> handle_download_result(conn, inline?)
  end

  def unlock(conn, %{"token" => token}) do
    inline? =
      conn.body_params["inline"] in ["1", "true"] || conn.params["inline"] in ["1", "true"]

    password = Map.get(conn.body_params, "password")
    domain = conn.assigns[:current_domain]
    ip = ClientIP.get(conn)

    pair_check = RateLimiter.check({:share_unlock, ip, token}, 10, 300)
    ip_check = RateLimiter.check({:share_unlock_ip, ip}, 30, 300)

    case {pair_check, ip_check} do
      {{:deny, _}, _} ->
        render_rate_limited(conn, false)

      {_, {:deny, ip_count}} ->
        render_rate_limited(conn, ip_count > 30)

      _ ->
        Files.resolve_share_download(token,
          domain: domain,
          password: password,
          inline: inline?,
          request_meta: request_meta(conn)
        )
        |> handle_download_result(conn, inline?)
    end
  end

  def direct_public(conn, %{"path" => segments}) when is_list(segments) do
    domain = conn.assigns[:current_domain]
    raw_path = Enum.join(segments, "/")
    inline? = conn.params["inline"] in ["1", "true"]

    if domain do
      case Files.resolve_public_download(domain, raw_path,
             inline: inline?,
             request_meta: request_meta(conn)
           ) do
        {:ok, presigned_url, _file} ->
          redirect(conn, external: presigned_url)

        {:error, :verifying} ->
          conn
          |> put_resp_header("retry-after", "5")
          |> put_status(:service_unavailable)
          |> render(:unavailable,
            title: "Verification in Progress",
            message:
              "This file is currently completing SHA-256 integrity verification. Please retry in a few seconds."
          )

        {:error, _} ->
          resolve_folder_fallback(conn, domain, segments, raw_path, inline?)
      end
    else
      send_resp(conn, 404, "Not found")
    end
  end

  defp resolve_folder_fallback(conn, domain, segments, raw_path, inline?) do
    case Files.resolve_public_folder_page(domain, raw_path) do
      {:ok, page_data} ->
        CludWeb.FolderDownloadController.render_public_page(conn, page_data)

      {:error, :not_found} ->
        if length(segments) >= 2 and List.last(segments) == "latest" do
          parent_path = segments |> Enum.slice(0..-2//1) |> Enum.join("/")
          match = conn.params["match"]

          case Files.resolve_public_folder_latest(domain, parent_path,
                 match: match,
                 platform: conn.params["platform"],
                 arch: conn.params["arch"],
                 ext: conn.params["ext"],
                 inline: inline?,
                 request_meta: request_meta(conn)
               ) do
            {:ok, presigned_url, _file} ->
              redirect(conn, external: presigned_url)

            {:error, :verifying} ->
              conn
              |> put_resp_header("retry-after", "5")
              |> put_status(:service_unavailable)
              |> render(:unavailable,
                title: "Verification in Progress",
                message:
                  "This file is currently completing SHA-256 integrity verification. Please retry in a few seconds."
              )

            {:error, _} ->
              send_resp(conn, 404, "Not found")
          end
        else
          send_resp(conn, 404, "Not found")
        end
    end
  end

  defp handle_download_result(result, conn, inline?) do
    case result do
      {:ok, presigned_url, _file} ->
        redirect(conn, external: presigned_url)

      {:error, :password_required, link} ->
        conn
        |> put_status(:ok)
        |> render(:password, link: link, error: nil, inline: inline?)

      {:error, :invalid_password, link} ->
        conn
        |> put_status(:unauthorized)
        |> render(:password, link: link, error: "Incorrect password.", inline: inline?)

      {:error, :verifying} ->
        conn
        |> put_resp_header("retry-after", "5")
        |> put_status(:service_unavailable)
        |> render(:unavailable,
          title: "Verification in Progress",
          message:
            "This file is currently completing SHA-256 integrity verification. Please retry in a few seconds."
        )

      {:error, :expired} ->
        conn
        |> put_status(:gone)
        |> render(:unavailable,
          title: "Link Expired",
          message: "This file or download link has expired and is no longer available."
        )

      {:error, :limit_reached} ->
        conn
        |> put_status(:gone)
        |> render(:unavailable,
          title: "Download Limit Reached",
          message: "This download link has reached its maximum allowed number of downloads."
        )

      {:error, _} ->
        conn
        |> put_status(:not_found)
        |> render(:unavailable,
          title: "File Not Found",
          message: "This download link is invalid, revoked, or no longer exists."
        )
    end
  end

  defp render_rate_limited(conn, taint?) do
    conn =
      if taint?,
        do: put_resp_header(conn, "x-edge-taint", "clud_link_password_bruteforce"),
        else: conn

    conn
    |> put_resp_header("retry-after", "300")
    |> put_status(:too_many_requests)
    |> render(:unavailable,
      title: "Too Many Attempts",
      message: "Too many password attempts. Please wait a few minutes before trying again."
    )
  end

  defp request_meta(conn) do
    %{
      client_ip: ClientIP.get(conn),
      user_agent: get_req_header(conn, "user-agent") |> List.first(),
      referer: get_req_header(conn, "referer") |> List.first()
    }
  end
end

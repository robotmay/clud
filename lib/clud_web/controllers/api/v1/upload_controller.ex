defmodule CludWeb.Api.V1.UploadController do
  use CludWeb, :controller

  alias Clud.Files
  alias Clud.Files.PathUtil
  alias CludWeb.Api.V1.JsonHelpers
  alias CludWeb.{ClientIP, RateLimiter}

  def init(conn, params) do
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))
    raw_path = params["path"] || ""
    ip = ClientIP.get(conn)

    actor =
      (conn.assigns[:api_token] && conn.assigns.api_token.id) ||
        (conn.assigns[:api_user] && conn.assigns.api_user.id)

    with {:allow, _} <- RateLimiter.check({:upload_init, actor, ip}, 60, 60),
         {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, parsed} <- PathUtil.parse_file_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "upload", domain, parsed.path),
         init_params = build_init_params(conn, params, parsed.path),
         {:ok, result} <- Files.init_upload(domain, init_params) do
      conn
      |> put_status(:created)
      |> json(result)
    else
      {:deny, _} ->
        conn
        |> put_status(:too_many_requests)
        |> json(%{
          error: "rate_limited",
          message: "Too many upload init requests. Try again shortly."
        })

      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: to_string_code(reason), message: msg})
    end
  end

  def parts(conn, %{"id" => upload_id} = params) do
    part_numbers = params["part_numbers"] || []

    case Files.get_file(upload_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      file ->
        with :ok <- JsonHelpers.authorize_scope(conn, "upload", file.domain, file.path),
             {:ok, signed_parts} <- Files.sign_upload_parts(upload_id, part_numbers) do
          json(conn, %{upload_id: upload_id, parts: signed_parts})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: to_string_code(reason), message: msg})
        end
    end
  end

  def complete(conn, %{"id" => upload_id} = params) do
    case Files.get_file(upload_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      file ->
        with :ok <- JsonHelpers.authorize_scope(conn, "upload", file.domain, file.path),
             {:ok, %{file: ready_file, share_link: link}} <-
               Files.complete_upload(upload_id, params) do
          json(conn, %{
            file: JsonHelpers.serialize_file(conn, ready_file, link)
          })
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: to_string_code(reason), message: msg})
        end
    end
  end

  def abort(conn, %{"id" => upload_id}) do
    case Files.get_file(upload_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      file ->
        with :ok <- JsonHelpers.authorize_scope(conn, "upload", file.domain, file.path),
             :ok <- Files.abort_upload(upload_id) do
          json(conn, %{status: "aborted"})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: to_string_code(reason), message: msg})
        end
    end
  end

  defp build_init_params(conn, params, clean_path) do
    %{
      path: clean_path,
      size_bytes: params["size_bytes"],
      sha256: params["sha256"],
      content_type: params["content_type"],
      is_public: params["is_public"],
      create_share_link: Map.get(params, "create_share_link", true),
      max_downloads: params["max_downloads"],
      password: params["password"],
      link_label: params["link_label"],
      uploaded_by_id: conn.assigns[:api_user] && conn.assigns.api_user.id,
      api_token_id: conn.assigns[:api_token] && conn.assigns.api_token.id
    }
    |> maybe_put_expires_in(params)
  end

  defp maybe_put_expires_in(map, params) do
    if Map.has_key?(params, "expires_in") do
      Map.put(map, :expires_in, params["expires_in"])
    else
      map
    end
  end

  defp to_string_code(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp to_string_code({atom, _, _}) when is_atom(atom), do: Atom.to_string(atom)
  defp to_string_code(_), do: "error"
end

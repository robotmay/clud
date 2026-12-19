defmodule CludWeb.Api.V1.FolderController do
  use CludWeb, :controller

  alias Clud.Files
  alias Clud.Files.{Folder, FolderShareLink, PathUtil}
  alias CludWeb.Api.V1.JsonHelpers

  def show(conn, %{"path" => segments} = params) do
    raw_path = Enum.join(segments, "/")
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))

    with {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, %{path: clean_path}} when is_binary(clean_path) <-
           PathUtil.parse_folder_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "read", domain, clean_path),
         %Folder{} = folder <-
           Files.get_folder_by_path(domain, clean_path) || {:error, :folder_not_found} do
      json(conn, %{
        folder: JsonHelpers.serialize_folder(conn, domain, folder),
        share_links:
          Enum.map(
            folder.folder_share_links,
            &JsonHelpers.serialize_folder_link(conn, domain, &1)
          )
      })
    else
      {:ok, %{path: nil}} ->
        {status, msg} = JsonHelpers.format_error(:invalid_path)
        conn |> put_status(status) |> json(%{error: "invalid_path", message: msg})

      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
    end
  end

  def update(conn, %{"path" => segments} = params) do
    raw_path = Enum.join(segments, "/")
    domain_param = params["domain"] || List.first(get_req_header(conn, "x-clud-domain"))

    with {:ok, domain} <- JsonHelpers.resolve_target_domain(conn, domain_param),
         {:ok, %{path: clean_path}} when is_binary(clean_path) <-
           PathUtil.parse_folder_path(raw_path),
         :ok <- JsonHelpers.authorize_scope(conn, "upload", domain, clean_path),
         {:ok, folder} <- fetch_or_create_folder(domain, clean_path, params),
         {:ok, folder} <- maybe_update_is_public(folder, params),
         {:ok, updated} <- Files.update_folder_page(folder, extract_page_params(params)) do
      json(conn, %{
        folder: JsonHelpers.serialize_folder(conn, domain, updated),
        share_links:
          Enum.map(
            updated.folder_share_links,
            &JsonHelpers.serialize_folder_link(conn, domain, &1)
          )
      })
    else
      {:ok, %{path: nil}} ->
        {status, msg} = JsonHelpers.format_error(:invalid_path)
        conn |> put_status(status) |> json(%{error: "invalid_path", message: msg})

      {:error, reason} ->
        {status, msg} = JsonHelpers.format_error(reason)
        conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
    end
  end

  def create_link(conn, %{"id" => folder_id} = params) do
    case Files.get_folder(folder_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      %Folder{} = folder ->
        with :ok <- JsonHelpers.authorize_scope(conn, "upload", folder.domain, folder.path),
             {:ok, link} <-
               Files.create_folder_share_link(folder, %{
                 created_by_id: conn.assigns[:api_user] && conn.assigns.api_user.id,
                 label: params["label"],
                 password: params["password"],
                 expires_in: params["expires_in"],
                 max_downloads: params["max_downloads"]
               }) do
          conn
          |> put_status(:created)
          |> json(%{link: JsonHelpers.serialize_folder_link(conn, folder.domain, link)})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
        end
    end
  end

  def revoke_link(conn, %{"id" => link_id}) do
    case Files.get_folder_share_link(link_id) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "not_found"})

      %FolderShareLink{} = link ->
        folder = Files.get_folder!(link.folder_id)

        with :ok <- JsonHelpers.authorize_scope(conn, "delete", folder.domain, folder.path),
             {:ok, _} <- Files.revoke_folder_share_link(link) do
          json(conn, %{status: "revoked"})
        else
          {:error, reason} ->
            {status, msg} = JsonHelpers.format_error(reason)
            conn |> put_status(status) |> json(%{error: error_code(reason), message: msg})
        end
    end
  end

  defp fetch_or_create_folder(domain, clean_path, params) do
    case Files.get_folder_by_path(domain, clean_path) do
      %Folder{} = folder ->
        {:ok, folder}

      nil ->
        if JsonHelpers.parse_bool(params["create_if_missing"], false) do
          with {:ok, _created} <- Files.ensure_folder_path(domain, clean_path) do
            case Files.get_folder_by_path(domain, clean_path) do
              %Folder{} = folder -> {:ok, folder}
              nil -> {:error, :folder_not_found}
            end
          end
        else
          {:error, :folder_not_found}
        end
    end
  end

  defp maybe_update_is_public(folder, %{"is_public" => val}) do
    is_pub = JsonHelpers.parse_bool(val, folder.is_public)

    if is_pub != folder.is_public do
      folder
      |> Folder.changeset(%{is_public: is_pub})
      |> Clud.Repo.update()
    else
      {:ok, folder}
    end
  end

  defp maybe_update_is_public(folder, _), do: {:ok, folder}

  defp extract_page_params(params) do
    %{}
    |> maybe_put_bool(params, "page_enabled")
    |> maybe_put_bool(params, "app_builds")
    |> maybe_put_val(params, "page_title")
    |> maybe_put_val(params, "page_description")
    |> maybe_put_val(params, "pinned_file_id")
    |> maybe_put_val(params, "pinned_subfolder_id")
  end

  defp maybe_put_bool(acc, params, key) do
    if Map.has_key?(params, key) do
      Map.put(acc, key, JsonHelpers.parse_bool(params[key], false))
    else
      acc
    end
  end

  defp maybe_put_val(acc, params, key) do
    if Map.has_key?(params, key) do
      Map.put(acc, key, params[key])
    else
      acc
    end
  end

  defp error_code(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp error_code(_), do: "error"
end

defmodule CludWeb.ApiFolderTest do
  use CludWeb.ConnCase, async: false

  alias Clud.{Accounts, Domains, Files, Repo}
  alias Clud.Files.StoredFile

  setup do
    user = user_fixture()

    {:ok, domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    {:ok, _tok, secret} = Accounts.create_api_token(user, %{name: "Folder API Test"})
    %{user: user, domain: domain, secret: secret}
  end

  defp insert_ready_file!(domain, path) do
    folder_path = Path.dirname(path) |> then(fn d -> if d == ".", do: nil, else: d end)
    {:ok, folder} = Files.ensure_folder_path(domain, folder_path)
    filename = Path.basename(path)

    {:ok, file} =
      %StoredFile{}
      |> StoredFile.changeset(%{
        domain_id: domain.id,
        folder_id: folder && folder.id,
        filename: filename,
        path: path,
        s3_key: "#{domain.root_prefix}/#{Ecto.UUID.generate()}/#{filename}",
        size_bytes: 512,
        content_type: "application/octet-stream",
        sha256: String.duplicate("b", 64),
        sha256_verified: true,
        upload_status: "ready",
        is_public: false
      })
      |> Repo.insert()

    file
  end

  test "GET /api/v1/folders/*path, PATCH with app_builds + create_if_missing, and GET /api/v1/files/*path folder metadata",
       %{user: user, domain: domain, secret: secret} do
    # PATCH with create_if_missing creates folder and sets app_builds + page_enabled
    patch_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> patch("/api/v1/folders/releases/my-app", %{
        "create_if_missing" => true,
        "page_enabled" => true,
        "app_builds" => true,
        "page_title" => "My App"
      })

    patch_json = json_response(patch_conn, 200)
    assert patch_json["folder"]["path"] == "releases/my-app"
    assert patch_json["folder"]["page_enabled"] == true
    assert patch_json["folder"]["app_builds"] == true
    assert patch_json["folder"]["page_title"] == "My App"
    assert patch_json["share_links"] == []

    # Create a folder share link and verify GET /api/v1/folders/*path returns it
    folder_id = patch_json["folder"]["id"]

    link_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> post("/api/v1/folders/#{folder_id}/links", %{"label" => "QA"})

    assert json_response(link_conn, 201)["link"]["label"] == "QA"

    show_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> get("/api/v1/folders/releases/my-app")

    show_json = json_response(show_conn, 200)
    assert show_json["folder"]["app_builds"] == true
    assert length(show_json["share_links"]) == 1

    # Pinning a file works via PATCH and GET /api/v1/files/*path includes folder object
    f = insert_ready_file!(domain, "releases/my-app/MyApp-1.0.dmg")

    pin_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> patch("/api/v1/folders/releases/my-app", %{"pinned_file_id" => f.id})

    assert json_response(pin_conn, 200)["folder"]["pinned_file_id"] == f.id

    list_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> get("/api/v1/files/releases/my-app")

    list_json = json_response(list_conn, 200)
    assert list_json["type"] == "folder"
    assert list_json["folder"]["app_builds"] == true
    assert list_json["folder"]["pinned_file_id"] == f.id

    # Folder-scoped token for `other` cannot read or create folders under `releases`
    {:ok, _tok, scoped_secret} =
      Accounts.create_api_token(user, %{
        name: "Other Scoped",
        domain_id: domain.id,
        folder_prefix: "other"
      })

    assert json_response(
             build_conn()
             |> put_req_header("authorization", "Bearer #{scoped_secret}")
             |> get("/api/v1/folders/releases/my-app"),
             403
           )["error"] == "forbidden"

    assert json_response(
             build_conn()
             |> put_req_header("authorization", "Bearer #{scoped_secret}")
             |> patch("/api/v1/folders/releases/new-folder", %{"create_if_missing" => true}),
             403
           )["error"] == "forbidden"
  end
end

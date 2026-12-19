defmodule CludWeb.ApiUploadTest do
  use CludWeb.ConnCase, async: false

  alias Clud.{Accounts, Domains, Storage}

  setup do
    user = user_fixture()

    {:ok, domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    {:ok, _api_token, secret} = Accounts.create_api_token(user, %{name: "CLI Test"})
    %{user: user, domain: domain, secret: secret}
  end

  test "full presigned upload lifecycle via REST API + secure download + public toggle", %{
    conn: conn,
    secret: secret
  } do
    content = "artifact-binary-payload-" <> :crypto.strong_rand_bytes(256)
    sha256 = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

    authed_conn = put_req_header(conn, "authorization", "Bearer #{secret}")

    init_conn =
      post(authed_conn, ~p"/api/v1/uploads/init", %{
        "path" => "llm/builds/artifact.bin",
        "size_bytes" => byte_size(content),
        "sha256" => sha256,
        "expires_in" => "7d"
      })

    init_json = json_response(init_conn, 201)
    assert init_json["mode"] == "single"

    {:ok, %{status: 200}} = Req.put(init_json["put_url"], body: content, decode_body: false)

    complete_conn =
      authed_conn
      |> recycle()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> post(~p"/api/v1/uploads/#{init_json["upload_id"]}/complete", %{})

    file_json = json_response(complete_conn, 200)["file"]
    assert file_json["sha256_verified"] == true
    assert file_json["path"] == "llm/builds/artifact.bin"
    assert is_binary(file_json["download_url"])
    assert is_nil(file_json["direct_url"])

    # Public direct path is 404 while private
    direct_404 = get(build_conn(), "/llm/builds/artifact.bin")
    assert response(direct_404, 404)

    # Share link redirects to S3 and downloads payload
    share_path = URI.parse(file_json["download_url"]).path
    dl_conn = get(build_conn(), share_path)
    s3_url = redirected_to(dl_conn, 302)
    assert {:ok, %{status: 200, body: ^content}} = Req.get(s3_url, decode_body: false)

    # Stats reflect download
    stats_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> get(~p"/api/v1/stats")

    stats = json_response(stats_conn, 200)
    assert stats["total_files"] >= 1
    assert stats["total_downloads"] >= 1

    # Folder listing includes file with domain preloaded
    list_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> get("/api/v1/files/llm/builds")

    list_json = json_response(list_conn, 200)
    assert list_json["type"] == "folder"
    assert length(list_json["files"]) == 1

    # Delete cleans up
    del_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> delete("/api/v1/files/llm/builds/artifact.bin")

    assert json_response(del_conn, 200)["status"] == "deleted"
    Storage.delete_object("files-example-com/#{file_json["id"]}/artifact.bin")
  end

  test "one-shot streaming PUT /api/v1/files/*path verifies SHA-256 and supports public direct path",
       %{
         secret: secret
       } do
    content = "streamed-llm-artifact-" <> :crypto.strong_rand_bytes(512)
    sha256 = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

    # Mismatched hash rejected with 422
    bad_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> put_req_header("x-content-sha256", String.duplicate("f", 64))
      |> put_req_header("content-type", "application/octet-stream")
      |> put("/api/v1/files/llm/streamed/test.txt", content)

    assert json_response(bad_conn, 422)["error"] == "hash_mismatch"

    # Valid hash succeeds and creates public direct path
    ok_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> put_req_header("x-content-sha256", sha256)
      |> put_req_header("x-clud-public", "true")
      |> put_req_header("x-clud-expires-in", "24h")
      |> put_req_header("content-type", "text/plain")
      |> put("/api/v1/files/llm/streamed/test.txt", content)

    file_json = json_response(ok_conn, 201)["file"]
    assert file_json["sha256_verified"] == true
    assert file_json["is_public"] == true
    assert is_binary(file_json["direct_url"])

    direct_conn = get(build_conn(), "/llm/streamed/test.txt")
    s3_url = redirected_to(direct_conn, 302)
    assert {:ok, %{status: 200, body: ^content}} = Req.get(s3_url, decode_body: false)

    Storage.delete_object("files-example-com/#{file_json["id"]}/test.txt")
  end

  test "folder download page update and folder share link API endpoints respect token scope", %{
    user: user,
    domain: domain,
    secret: secret
  } do
    content = "pellicle-api-payload"
    sha = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

    upload_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> put_req_header("x-content-sha256", sha)
      |> put_req_header("content-type", "application/octet-stream")
      |> put("/api/v1/files/pellicle/Pellicle-2.0.dmg", content)

    file_json = json_response(upload_conn, 201)["file"]

    # Update folder download page via PATCH /api/v1/folders/*path
    patch_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> patch("/api/v1/folders/pellicle", %{
        "page_enabled" => true,
        "page_title" => "Pellicle",
        "page_description" => "Via API"
      })

    folder_json = json_response(patch_conn, 200)["folder"]
    assert folder_json["page_enabled"] == true
    assert folder_json["page_title"] == "Pellicle"
    assert String.ends_with?(folder_json["page_url"], "/pellicle")
    assert String.ends_with?(folder_json["latest_url"], "/pellicle/latest")

    # Folder-scoped token for `llm` cannot mutate `pellicle`
    {:ok, _tok, scoped_secret} =
      Accounts.create_api_token(user, %{
        name: "LLM Only",
        domain_id: domain.id,
        folder_prefix: "llm"
      })

    forbidden_patch =
      build_conn()
      |> put_req_header("authorization", "Bearer #{scoped_secret}")
      |> patch("/api/v1/folders/pellicle", %{"page_enabled" => false})

    assert json_response(forbidden_patch, 403)["error"] == "forbidden"

    # Create and revoke folder share link via API
    link_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> post("/api/v1/folders/#{folder_json["id"]}/links", %{"label" => "API link"})

    link_json = json_response(link_conn, 201)["link"]
    assert String.contains?(link_json["url"], "/s/")
    assert String.ends_with?(link_json["latest_url"], "/latest")

    rev_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{secret}")
      |> delete("/api/v1/folder-links/#{link_json["id"]}")

    assert json_response(rev_conn, 200)["status"] == "revoked"

    Storage.delete_object("files-example-com/#{file_json["id"]}/Pellicle-2.0.dmg")
  end
end

defmodule Clud.SecurityTest do
  use CludWeb.ConnCase, async: false
  use Oban.Testing, repo: Clud.Repo

  alias Clud.{Accounts, Domains, Files, Repo, Storage}
  alias Clud.Files.StoredFile
  alias Clud.Workers.VerifyHashWorker
  alias CludWeb.Plugs.DomainResolver
  alias CludWeb.RateLimiter

  setup do
    RateLimiter.reset()
    user = user_fixture()

    {:ok, domain_a} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    {:ok, domain_b} =
      Domains.create_domain(%{
        host: "other.example.com",
        root_prefix: "other-example-com"
      })

    %{user: user, domain_a: domain_a, domain_b: domain_b}
  end

  test "never stores plaintext link_password in stored_files.metadata", %{domain_a: domain} do
    data = "password-protected-payload"
    sha = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain, %{
        path: "secrets/doc.txt",
        size_bytes: byte_size(data),
        sha256: sha,
        password: "my-super-secret-password"
      })

    pending = Repo.get!(StoredFile, init.upload_id)
    refute Map.has_key?(pending.metadata, "link_password")
    assert is_binary(pending.metadata["link_password_hash"])
    refute pending.metadata["link_password_hash"] == "my-super-secret-password"

    {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
    {:ok, %{file: ready, share_link: link}} = Files.complete_upload(init.upload_id)

    reloaded = Repo.get!(StoredFile, ready.id)
    refute Map.has_key?(reloaded.metadata, "link_password")
    refute Map.has_key?(reloaded.metadata, "link_password_hash")

    assert {:ok, _, _} =
             Files.resolve_share_download(link.token, password: "my-super-secret-password")

    Storage.delete_object(ready.s3_key)
  end

  test "folder-scoped API tokens cannot list domain root or read global stats", %{
    user: user,
    domain_a: domain_a
  } do
    secret_data = "root-secret"
    secret_sha = :crypto.hash(:sha256, secret_data) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain_a, %{
        path: "private/secret.txt",
        size_bytes: byte_size(secret_data),
        sha256: secret_sha
      })

    {:ok, %{status: 200}} = Req.put(init.put_url, body: secret_data, decode_body: false)
    {:ok, %{file: secret_file}} = Files.complete_upload(init.upload_id)

    {:ok, _tok, scoped_secret} =
      Accounts.create_api_token(user, %{
        name: "LLM Scoped",
        domain_id: domain_a.id,
        folder_prefix: "llm"
      })

    # Root GET /api/v1/files scopes automatically to `llm` and never leaks `private/secret.txt`
    list_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{scoped_secret}")
      |> get(~p"/api/v1/files")

    list_json = json_response(list_conn, 200)
    assert list_json["path"] == "llm"
    assert list_json["files"] == []

    # Direct access outside `llm` is forbidden
    forbidden_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{scoped_secret}")
      |> get("/api/v1/files/private/secret.txt")

    assert json_response(forbidden_conn, 403)["error"] == "forbidden"

    # Stats endpoint does not leak global file counts/domains to scoped tokens
    stats_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{scoped_secret}")
      |> get(~p"/api/v1/stats")

    stats_json = json_response(stats_conn, 200)
    assert stats_json["scoped"] == true
    refute Map.has_key?(stats_json, "total_files")
    refute Map.has_key?(stats_json, "per_domain")

    Storage.delete_object(secret_file.s3_key)
  end

  test "large files stay in verifying status until VerifyHashWorker completes", %{
    domain_a: domain
  } do
    orig_sync_max = Application.get_env(:clud, :sync_verify_max_bytes)

    try do
      Application.put_env(:clud, :sync_verify_max_bytes, 5)
      data = "0123456789abcdef"
      sha = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

      {:ok, init} =
        Files.init_upload(domain, %{
          path: "large/archive.bin",
          size_bytes: byte_size(data),
          sha256: sha
        })

      {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
      {:ok, %{file: file, share_link: link}} = Files.complete_upload(init.upload_id)

      assert file.upload_status == "verifying"
      refute file.sha256_verified

      # Download blocked with 503 while verifying
      dl_503 = get(build_conn(), "/d/#{link.token}")
      assert html_response(dl_503, 503) =~ "Verification in Progress"

      assert :ok = perform_job(VerifyHashWorker, %{"stored_file_id" => file.id})

      dl_302 = get(build_conn(), "/d/#{link.token}")
      assert redirected_to(dl_302, 302)

      Storage.delete_object(file.s3_key)
    after
      Application.put_env(:clud, :sync_verify_max_bytes, orig_sync_max)
    end
  end

  test "download link rejects GET password, enforces domain isolation, sets security headers, and rate-limits unlock",
       %{domain_a: domain_a, domain_b: domain_b} do
    data = "locked-payload"
    sha = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain_a, %{
        path: "vault/item.txt",
        size_bytes: byte_size(data),
        sha256: sha,
        password: "correct-password"
      })

    {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
    {:ok, %{file: file, share_link: link}} = Files.complete_upload(init.upload_id)

    # GET with ?password= does NOT unlock; prompts for password and sets no-referrer
    get_conn =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> get("/d/#{link.token}?password=correct-password")

    assert html_response(get_conn, 200) =~ "Protected File"
    assert get_resp_header(get_conn, "referrer-policy") == ["no-referrer"]
    assert get_resp_header(get_conn, "cache-control") == ["no-store"]

    # Cross-domain access to domain_a's token on domain_b returns 404
    cross_conn =
      build_conn()
      |> Map.put(:host, domain_b.host)
      |> get("/d/#{link.token}")

    assert html_response(cross_conn, 404) =~ "File Not Found"

    # Rate limit after 10 POST unlock attempts
    for _ <- 1..10 do
      bad =
        build_conn()
        |> Map.put(:host, domain_a.host)
        |> post("/d/#{link.token}", %{"password" => "wrong"})

      assert response(bad, 401)
    end

    throttled =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> post("/d/#{link.token}", %{"password" => "correct-password"})

    assert response(throttled, 429)

    Storage.delete_object(file.s3_key)
  end

  test "login rate limiter returns 429 and emits x-edge-taint past 20 failures", %{user: user} do
    for i <- 1..21 do
      conn =
        build_conn()
        |> put_req_header("x-real-ip", "203.0.113.55")
        |> post(~p"/login", %{
          "user" => %{"email" => user.email, "password" => "wrong-pw"}
        })

      cond do
        i <= 10 ->
          assert redirected_to(conn) == ~p"/login"

        i <= 20 ->
          assert conn.status == 429

        i > 20 ->
          assert conn.status == 429
          assert get_resp_header(conn, "x-edge-taint") == ["clud_login_bruteforce"]
      end
    end
  end

  test "presign_get restricts inline rendering to safe MIME types" do
    html_url =
      Storage.presign_get("k/evil.html",
        download_filename: "evil.html",
        content_type: "text/html",
        inline: true
      )

    assert URI.decode(html_url) =~ ~s(attachment; filename="evil.html")

    svg_url =
      Storage.presign_get("k/xss.svg",
        download_filename: "xss.svg",
        content_type: "image/svg+xml",
        inline: true
      )

    assert URI.decode(svg_url) =~ ~s(attachment; filename="xss.svg")

    png_url =
      Storage.presign_get("k/pic.png",
        download_filename: "pic.png",
        content_type: "image/png",
        inline: true
      )

    assert URI.decode(png_url) =~ ~s(inline; filename="pic.png")
  end

  test "DomainResolver.allowed_origin?/1 rejects sslip.io and unknown hosts" do
    assert DomainResolver.allowed_origin?(URI.parse("https://files.example.com"))
    assert DomainResolver.allowed_origin?(URI.parse("https://other.example.com"))
    refute DomainResolver.allowed_origin?(URI.parse("https://evil.203.0.113.10.sslip.io"))
    refute DomainResolver.allowed_origin?(URI.parse("https://attacker.example.com"))
  end

  test "pending upload cap prevents unbounded orphan initiation", %{domain_a: domain} do
    orig_cap = Application.get_env(:clud, :max_pending_uploads)

    try do
      Application.put_env(:clud, :max_pending_uploads, 1)
      sha = String.duplicate("a", 64)

      {:ok, init1} =
        Files.init_upload(domain, %{path: "cap/1.bin", size_bytes: 10, sha256: sha})

      assert {:error, :too_many_pending_uploads} =
               Files.init_upload(domain, %{path: "cap/2.bin", size_bytes: 10, sha256: sha})

      :ok = Files.abort_upload(init1.upload_id)
    after
      if orig_cap,
        do: Application.put_env(:clud, :max_pending_uploads, orig_cap),
        else: Application.delete_env(:clud, :max_pending_uploads)
    end
  end

  test "folder share link (/s/:token) enforces domain isolation, password unlock + rate limit, strict containment, max_downloads, and XSS escaping",
       %{domain_a: domain_a, domain_b: domain_b} do
    data_inside = "inside-folder-payload"
    sha_inside = :crypto.hash(:sha256, data_inside) |> Base.encode16(case: :lower)

    {:ok, init1} =
      Files.init_upload(domain_a, %{
        path: "pellicle/Pellicle-1.0.dmg",
        size_bytes: byte_size(data_inside),
        sha256: sha_inside
      })

    {:ok, %{status: 200}} = Req.put(init1.put_url, body: data_inside, decode_body: false)
    {:ok, %{file: file_inside}} = Files.complete_upload(init1.upload_id)

    data_outside = "outside-folder-secret"
    sha_outside = :crypto.hash(:sha256, data_outside) |> Base.encode16(case: :lower)

    {:ok, init2} =
      Files.init_upload(domain_a, %{
        path: "other-project/secret.txt",
        size_bytes: byte_size(data_outside),
        sha256: sha_outside
      })

    {:ok, %{status: 200}} = Req.put(init2.put_url, body: data_outside, decode_body: false)
    {:ok, %{file: file_outside}} = Files.complete_upload(init2.upload_id)

    data_deep = "too-deep-secret"
    sha_deep = :crypto.hash(:sha256, data_deep) |> Base.encode16(case: :lower)

    {:ok, init3} =
      Files.init_upload(domain_a, %{
        path: "pellicle/1.0/nested/secret.txt",
        size_bytes: byte_size(data_deep),
        sha256: sha_deep
      })

    {:ok, %{status: 200}} = Req.put(init3.put_url, body: data_deep, decode_body: false)
    {:ok, %{file: file_deep}} = Files.complete_upload(init3.upload_id)

    folder = Files.get_folder_by_path(domain_a, "pellicle")

    {:ok, _folder} =
      Files.update_folder_page(folder, %{
        page_description: "Notes <script>alert(1)</script>"
      })

    {:ok, link} =
      Files.create_folder_share_link(folder, %{
        password: "secret-folder-pw",
        max_downloads: 1
      })

    # Cross-domain access returns 404
    cross_conn =
      build_conn()
      |> Map.put(:host, domain_b.host)
      |> get("/s/#{link.token}")

    assert html_response(cross_conn, 404) =~ "Page Not Found"

    # GET with ?password= does NOT unlock and sets security headers
    get_conn =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> get("/s/#{link.token}?password=secret-folder-pw")

    assert html_response(get_conn, 200) =~ "Protected Download Page"
    assert get_resp_header(get_conn, "referrer-policy") == ["no-referrer"]
    assert get_resp_header(get_conn, "cache-control") == ["no-store"]

    # Unauthenticated direct file download redirects back to /s/:token
    locked_dl =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> get("/s/#{link.token}/file/#{file_inside.id}")

    assert redirected_to(locked_dl, 302) == "/s/#{link.token}"

    # Unlock via POST into session
    unlock_conn =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> post("/s/#{link.token}", %{"password" => "secret-folder-pw"})

    assert redirected_to(unlock_conn, 302) == "/s/#{link.token}"

    # Viewing unlocked page escapes HTML in description and does NOT consume max_downloads
    authed_conn = recycle(unlock_conn) |> Map.put(:host, domain_a.host)
    page_conn = get(authed_conn, "/s/#{link.token}")
    page_html = html_response(page_conn, 200)
    assert page_html =~ "Pellicle-1.0.dmg"
    assert page_html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute page_html =~ "<script>alert(1)</script>"

    # Strict containment: outside file and 2-level-deep file return 404
    assert response(
             authed_conn
             |> recycle()
             |> Map.put(:host, domain_a.host)
             |> get("/s/#{link.token}/file/#{file_outside.id}"),
             404
           )

    assert response(
             authed_conn
             |> recycle()
             |> Map.put(:host, domain_a.host)
             |> get("/s/#{link.token}/file/#{file_deep.id}"),
             404
           )

    # First real download succeeds and consumes the single max_downloads slot
    dl1 =
      authed_conn
      |> recycle()
      |> Map.put(:host, domain_a.host)
      |> get("/s/#{link.token}/file/#{file_inside.id}")

    assert redirected_to(dl1, 302)

    # Second download / page load hits max_downloads limit (410 Gone)
    dl2 =
      authed_conn
      |> recycle()
      |> Map.put(:host, domain_a.host)
      |> get("/s/#{link.token}/latest")

    assert html_response(dl2, 410) =~ "Download Limit Reached"

    # Rate limit test on a fresh link
    {:ok, rl_link} = Files.create_folder_share_link(folder, %{password: "pw-123"})

    for _ <- 1..10 do
      bad =
        build_conn()
        |> Map.put(:host, domain_a.host)
        |> post("/s/#{rl_link.token}", %{"password" => "wrong"})

      assert response(bad, 401)
    end

    throttled =
      build_conn()
      |> Map.put(:host, domain_a.host)
      |> post("/s/#{rl_link.token}", %{"password" => "pw-123"})

    assert response(throttled, 429)

    Storage.delete_object(file_inside.s3_key)
    Storage.delete_object(file_outside.s3_key)
    Storage.delete_object(file_deep.s3_key)
  end
end

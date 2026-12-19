defmodule Clud.DownloadPageTest do
  use CludWeb.ConnCase, async: false
  use Oban.Testing, repo: Clud.Repo

  import Ecto.Query
  alias Clud.{Domains, Files, Repo, Storage}
  alias Clud.Files.{Folder, StoredFile}

  setup do
    {:ok, domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    %{domain: domain}
  end

  defp upload_ready_file(domain, path, body, opts \\ []) do
    content = body || "payload-#{path}-" <> :crypto.strong_rand_bytes(16)
    sha = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain, %{
        path: path,
        size_bytes: byte_size(content),
        sha256: sha,
        is_public: Keyword.get(opts, :is_public, false),
        expires_in: Keyword.get(opts, :expires_in)
      })

    {:ok, %{status: 200}} = Req.put(init.put_url, body: content, decode_body: false)
    {:ok, %{file: file}} = Files.complete_upload(init.upload_id)

    if ts = Keyword.get(opts, :inserted_at) do
      from(f in StoredFile, where: f.id == ^file.id)
      |> Repo.update_all(set: [inserted_at: ts, updated_at: ts])

      Files.get_file!(file.id)
    else
      file
    end
  end

  test "flat folder public page highlights newest file, lists previous versions, and serves /latest with ?match=",
       %{domain: domain} do
    t1 = ~U[2026-12-01 10:00:00Z]
    t2 = ~U[2026-12-02 10:00:00Z]

    f1 = upload_ready_file(domain, "pellicle/Pellicle-0.1.0.dmg", "v01", inserted_at: t1)
    f2 = upload_ready_file(domain, "pellicle/Pellicle-0.2.0.dmg", "v02", inserted_at: t2)

    folder = Files.get_folder_by_path(domain, "pellicle")

    # Private before enabling page
    assert response(get(build_conn(), "/pellicle"), 404)
    assert response(get(build_conn(), "/pellicle/latest"), 404)

    {:ok, _updated} =
      Files.update_folder_page(folder, %{
        page_enabled: true,
        page_title: "Pellicle",
        page_description: "Screen capture tool for macOS"
      })

    page_conn = get(build_conn(), "/pellicle")
    html = html_response(page_conn, 200)
    assert html =~ "Pellicle"
    assert html =~ "Screen capture tool for macOS"
    assert html =~ "Pellicle-0.2.0.dmg"
    assert html =~ "Pellicle-0.1.0.dmg"
    assert html =~ "Previous Versions"

    # /latest redirects to newest file
    latest_conn = get(build_conn(), "/pellicle/latest")
    s3_url = redirected_to(latest_conn, 302)
    assert {:ok, %{status: 200, body: "v02"}} = Req.get(s3_url, decode_body: false)

    # ?match= filters across active files
    match_conn = get(build_conn(), "/pellicle/latest?match=0.1.0")
    s3_url_old = redirected_to(match_conn, 302)
    assert {:ok, %{status: 200, body: "v01"}} = Req.get(s3_url_old, decode_body: false)

    # Direct file access works under page_enabled folder
    direct_conn = get(build_conn(), "/pellicle/Pellicle-0.1.0.dmg")
    assert redirected_to(direct_conn, 302)

    Storage.delete_object(f1.s3_key)
    Storage.delete_object(f2.s3_key)
  end

  test "subfolder release mode highlights newest release folder and enforces 1-level visibility boundary",
       %{domain: domain} do
    t1 = ~U[2026-12-01 10:00:00Z]
    t2 = ~U[2026-12-03 10:00:00Z]
    t3 = ~U[2026-12-04 10:00:00Z]

    f_old =
      upload_ready_file(domain, "pellicle/1.0.0/Pellicle-1.0.0.dmg", "100-dmg", inserted_at: t1)

    f_mac =
      upload_ready_file(domain, "pellicle/1.1.0/Pellicle-1.1.0-arm64.dmg", "110-mac",
        inserted_at: t2
      )

    f_linux =
      upload_ready_file(domain, "pellicle/1.1.0/Pellicle-1.1.0.AppImage", "110-linux",
        inserted_at: t3
      )

    f_deep =
      upload_ready_file(domain, "pellicle/1.1.0/debug/symbols.tar.gz", "deep-secret",
        inserted_at: t3
      )

    folder = Files.get_folder_by_path(domain, "pellicle")
    {:ok, _} = Files.update_folder_page(folder, %{page_enabled: true})

    html = html_response(get(build_conn(), "/pellicle"), 200)
    assert html =~ "Latest Release"
    assert html =~ "1.1.0"
    assert html =~ "Pellicle-1.1.0-arm64.dmg"
    assert html =~ "Pellicle-1.1.0.AppImage"
    assert html =~ "Previous Releases"
    assert html =~ "1.0.0"
    refute html =~ "symbols.tar.gz"

    # /latest?match=arm64 picks matching asset in latest release
    mac_conn = get(build_conn(), "/pellicle/latest?match=arm64")

    assert {:ok, %{status: 200, body: "110-mac"}} =
             Req.get(redirected_to(mac_conn, 302), decode_body: false)

    # /latest picks newest asset in latest release
    latest_conn = get(build_conn(), "/pellicle/latest")

    assert {:ok, %{status: 200, body: "110-linux"}} =
             Req.get(redirected_to(latest_conn, 302), decode_body: false)

    # 1-level-deep file is downloadable, 2-level-deep file is blocked (404)
    assert redirected_to(get(build_conn(), "/pellicle/1.1.0/Pellicle-1.1.0-arm64.dmg"), 302)
    assert response(get(build_conn(), "/pellicle/1.1.0/debug/symbols.tar.gz"), 404)

    Enum.each([f_old, f_mac, f_linux, f_deep], &Storage.delete_object(&1.s3_key))
  end

  test "mixed folder chooses newest mode, supports pinning, preserves pin on overwrite, and clears pin on delete",
       %{domain: domain} do
    t1 = ~U[2026-12-01 10:00:00Z]
    t2 = ~U[2026-12-02 10:00:00Z]
    t3 = ~U[2026-12-05 10:00:00Z]

    f_rel =
      upload_ready_file(domain, "pellicle/1.0.0/Pellicle-1.0.0.dmg", "rel-1", inserted_at: t1)

    f_loose =
      upload_ready_file(domain, "pellicle/Pellicle-nightly.dmg", "nightly-1", inserted_at: t2)

    folder = Files.get_folder_by_path(domain, "pellicle")
    {:ok, folder} = Files.update_folder_page(folder, %{page_enabled: true})

    # Loose nightly file is newer than release subfolder -> flat mode featured
    assert redirected_to(get(build_conn(), "/pellicle/latest"), 302)
    html1 = html_response(get(build_conn(), "/pellicle"), 200)
    assert html1 =~ "Pellicle-nightly.dmg"
    assert html1 =~ "Release Folders"

    # Pin the release subfolder -> switches to pinned release mode
    sub = Files.get_folder_by_path(domain, "pellicle/1.0.0")
    {:ok, folder} = Files.pin_folder_subfolder(folder, sub.id)
    html2 = html_response(get(build_conn(), "/pellicle"), 200)
    assert html2 =~ "Pinned Release"

    assert {:ok, %{status: 200, body: "rel-1"}} =
             Req.get(redirected_to(get(build_conn(), "/pellicle/latest"), 302),
               decode_body: false
             )

    # Pin the loose file
    {:ok, folder} = Files.pin_folder_file(folder, f_loose.id)
    assert folder.pinned_subfolder_id == nil
    assert folder.pinned_file_id == f_loose.id

    # Overwriting pinned file path transfers pin to the new StoredFile
    f_loose_v2 =
      upload_ready_file(domain, "pellicle/Pellicle-nightly.dmg", "nightly-2", inserted_at: t3)

    reloaded_folder = Files.get_folder!(folder.id)
    assert reloaded_folder.pinned_file_id == f_loose_v2.id

    assert {:ok, %{status: 200, body: "nightly-2"}} =
             Req.get(redirected_to(get(build_conn(), "/pellicle/latest"), 302),
               decode_body: false
             )

    # Deleting pinned file clears the pin
    :ok = Files.delete_file(f_loose_v2)
    cleared_folder = Files.get_folder!(folder.id)
    assert cleared_folder.pinned_file_id == nil

    # Mutual exclusivity rejected if both pin IDs supplied
    assert {:error, %Ecto.Changeset{}} =
             Files.update_folder_page(cleared_folder, %{
               pinned_file_id: f_rel.id,
               pinned_subfolder_id: sub.id
             })

    Storage.delete_object(f_rel.s3_key)
  end

  test "literal file named latest takes precedence over /latest redirect", %{domain: domain} do
    f_real =
      upload_ready_file(domain, "pellicle/Pellicle-1.0.dmg", "real-dmg",
        inserted_at: ~U[2026-12-01 10:00:00Z]
      )

    f_lit =
      upload_ready_file(domain, "pellicle/latest", "literal-latest",
        inserted_at: ~U[2026-12-02 10:00:00Z]
      )

    folder = Files.get_folder_by_path(domain, "pellicle")
    {:ok, _} = Files.update_folder_page(folder, %{page_enabled: true})

    conn = get(build_conn(), "/pellicle/latest")
    s3_url = redirected_to(conn, 302)
    assert {:ok, %{status: 200, body: "literal-latest"}} = Req.get(s3_url, decode_body: false)

    Storage.delete_object(f_real.s3_key)
    Storage.delete_object(f_lit.s3_key)
  end

  test "reserved top-level folder names cannot enable public vanity URLs but support /s/:token",
       %{
         domain: domain
       } do
    {:ok, admin_folder} = Files.create_folder(domain, "admin/releases")

    assert Folder.reserved_top_segment?(admin_folder.path)

    assert {:error, %Ecto.Changeset{} = cs} =
             Files.update_folder_page(admin_folder, %{page_enabled: true})

    assert {"cannot enable public vanity URL for reserved path prefix; use a folder share link instead",
            _} = cs.errors[:page_enabled]

    f = upload_ready_file(domain, "admin/releases/tool.bin", "tool-bin")
    {:ok, link} = Files.create_folder_share_link(admin_folder)

    assert html_response(get(build_conn(), "/s/#{link.token}"), 200) =~ "tool.bin"

    assert {:ok, %{status: 200, body: "tool-bin"}} =
             Req.get(redirected_to(get(build_conn(), "/s/#{link.token}/latest"), 302),
               decode_body: false
             )

    Storage.delete_object(f.s3_key)
  end

  test "verifying-only folder returns 503 on /latest", %{domain: domain} do
    orig_sync_max = Application.get_env(:clud, :sync_verify_max_bytes)

    try do
      Application.put_env(:clud, :sync_verify_max_bytes, 4)
      data = "0123456789"
      sha = :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

      {:ok, init} =
        Files.init_upload(domain, %{
          path: "pellicle/big.dmg",
          size_bytes: byte_size(data),
          sha256: sha
        })

      {:ok, %{status: 200}} = Req.put(init.put_url, body: data, decode_body: false)
      {:ok, %{file: file}} = Files.complete_upload(init.upload_id)

      folder = Files.get_folder_by_path(domain, "pellicle")
      {:ok, _} = Files.update_folder_page(folder, %{page_enabled: true})

      conn = get(build_conn(), "/pellicle/latest")
      assert html_response(conn, 503) =~ "Verification in Progress"

      Storage.delete_object(file.s3_key)
    after
      Application.put_env(:clud, :sync_verify_max_bytes, orig_sync_max)
    end
  end
end

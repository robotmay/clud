defmodule Clud.AppBuildsPageTest do
  use CludWeb.ConnCase, async: false

  alias Clud.{Domains, Files, Repo}
  alias Clud.Files.{Folder, StoredFile}

  setup do
    {:ok, domain} =
      Domains.create_domain(%{
        host: "builds.example.com",
        root_prefix: "builds-example-com",
        is_primary: true
      })

    %{domain: domain}
  end

  defp insert_ready_file!(domain, path, opts \\ []) do
    folder_path = Path.dirname(path) |> then(fn d -> if d == ".", do: nil, else: d end)
    {:ok, folder} = Files.ensure_folder_path(domain, folder_path)
    filename = Path.basename(path)
    sha = Keyword.get(opts, :sha256, String.duplicate("a", 64))
    size_bytes = Keyword.get(opts, :size_bytes, 1_024_000)

    {:ok, file} =
      %StoredFile{}
      |> StoredFile.changeset(%{
        domain_id: domain.id,
        folder_id: folder && folder.id,
        filename: filename,
        path: path,
        s3_key: "#{domain.root_prefix}/#{Ecto.UUID.generate()}/#{filename}",
        size_bytes: size_bytes,
        content_type: "application/octet-stream",
        sha256: sha,
        sha256_verified: true,
        upload_status: "ready",
        is_public: false
      })
      |> Repo.insert()

    if ts = Keyword.get(opts, :inserted_at) do
      import Ecto.Query

      from(f in StoredFile, where: f.id == ^file.id)
      |> Repo.update_all(set: [inserted_at: ts, updated_at: ts])

      Files.get_file!(file.id)
    else
      file
    end
  end

  defp redirected_filename(conn) do
    location = redirected_to(conn, 302)
    uri = URI.parse(location)
    params = URI.decode_query(uri.query || "")

    case params["response-content-disposition"] do
      nil ->
        uri.path |> String.split("/") |> List.last()

      disp ->
        case Regex.run(~r/filename="([^"]+)"/, disp) do
          [_, name] -> name
          _ -> nil
        end
    end
  end

  test "flat app_builds folder groups latest version builds by platform, separates checksums, and filters /latest",
       %{domain: domain} do
    t1 = ~U[2026-12-01 10:00:00Z]
    t2 = ~U[2026-12-10 10:00:00Z]

    _old_mac = insert_ready_file!(domain, "pellicle/Pellicle-1.1.0-arm64.dmg", inserted_at: t1)

    _old_win =
      insert_ready_file!(domain, "pellicle/Pellicle-1.1.0-win64-setup.exe", inserted_at: t1)

    _mac_arm = insert_ready_file!(domain, "pellicle/Pellicle-1.2.0-arm64.dmg", inserted_at: t2)
    _mac_intel = insert_ready_file!(domain, "pellicle/Pellicle-1.2.0-x86_64.dmg", inserted_at: t2)
    _win = insert_ready_file!(domain, "pellicle/Pellicle-1.2.0-win64-setup.exe", inserted_at: t2)

    _linux =
      insert_ready_file!(domain, "pellicle/Pellicle-1.2.0-x86_64.AppImage", inserted_at: t2)

    _sums = insert_ready_file!(domain, "pellicle/SHA256SUMS", inserted_at: t2, size_bytes: 256)

    folder = Files.get_folder_by_path(domain, "pellicle")

    {:ok, _} =
      Files.update_folder_page(folder, %{
        page_enabled: true,
        app_builds: true,
        page_title: "Pellicle"
      })

    html =
      build_conn()
      |> put_req_header("user-agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5)")
      |> get("/pellicle")
      |> html_response(200)

    assert html =~ "App Builds"
    assert html =~ "v1.2.0"
    assert html =~ "Apple Silicon"
    assert html =~ "Intel"
    assert html =~ "DMG"
    assert html =~ "Installer (EXE)"
    assert html =~ "AppImage"
    assert html =~ "Your OS"
    assert html =~ "Checksums & Metadata"
    assert html =~ "SHA256SUMS"
    assert html =~ "Previous Versions"
    assert html =~ "v1.1.0"

    assert redirected_filename(get(build_conn(), "/pellicle/latest?platform=macos&arch=arm64")) ==
             "Pellicle-1.2.0-arm64.dmg"

    assert redirected_filename(get(build_conn(), "/pellicle/latest?platform=macos&arch=intel")) ==
             "Pellicle-1.2.0-x86_64.dmg"

    assert redirected_filename(get(build_conn(), "/pellicle/latest?platform=windows")) ==
             "Pellicle-1.2.0-win64-setup.exe"

    assert redirected_filename(get(build_conn(), "/pellicle/latest?platform=linux&ext=appimage")) ==
             "Pellicle-1.2.0-x86_64.AppImage"
  end

  test "universal build fallback works on /latest?platform=macos&arch=arm64 and prerelease highlights latest stable",
       %{domain: domain} do
    _stable = insert_ready_file!(domain, "app/App-1.2.0-universal.dmg")
    _beta = insert_ready_file!(domain, "app/App-1.3.0-beta.1-universal.dmg")

    folder = Files.get_folder_by_path(domain, "app")
    {:ok, _} = Files.update_folder_page(folder, %{page_enabled: true, app_builds: true})

    html = html_response(get(build_conn(), "/app"), 200)
    assert html =~ "v1.3.0-beta.1"
    assert html =~ "Beta"
    assert html =~ "Latest Stable"
    assert html =~ "v1.2.0"

    assert redirected_filename(get(build_conn(), "/app/latest?platform=macos&arch=arm64")) ==
             "App-1.3.0-beta.1-universal.dmg"
  end

  test "subfolder release mode with app_builds inherits version from subfolder name and respects pinning",
       %{domain: domain} do
    f_old = insert_ready_file!(domain, "desk/v1.0.0/Desk-arm64.dmg")
    _f_new = insert_ready_file!(domain, "desk/v1.1.0+42/Desk-arm64.dmg")

    folder = Files.get_folder_by_path(domain, "desk")
    sub_old = Files.get_folder_by_path(domain, "desk/v1.0.0")

    {:ok, folder} = Files.update_folder_page(folder, %{page_enabled: true, app_builds: true})

    html1 = html_response(get(build_conn(), "/desk"), 200)
    assert html1 =~ "v1.1.0"
    assert html1 =~ "Build 42"

    {:ok, _} = Files.pin_folder_subfolder(folder, sub_old.id)
    html2 = html_response(get(build_conn(), "/desk"), 200)
    assert html2 =~ "Pinned Version"
    assert html2 =~ "v1.0.0"

    assert redirected_filename(get(build_conn(), "/desk/latest")) == f_old.filename
  end

  test "folder share link /s/:token and /s/:token/latest support app_builds on reserved paths",
       %{domain: domain} do
    _mac = insert_ready_file!(domain, "admin/apps/Client-2.0.0-arm64.dmg")
    _win = insert_ready_file!(domain, "admin/apps/Client-2.0.0-x64.msi")

    folder = Files.get_folder_by_path(domain, "admin/apps")
    assert Folder.reserved_top_segment?(folder.path)

    {:ok, folder} = Files.update_folder_page(folder, %{app_builds: true})
    {:ok, link} = Files.create_folder_share_link(folder)

    html = html_response(get(build_conn(), "/s/#{link.token}"), 200)
    assert html =~ "App Builds"
    assert html =~ "v2.0.0"
    assert html =~ "MSI"

    assert redirected_filename(get(build_conn(), "/s/#{link.token}/latest?platform=windows")) ==
             "Client-2.0.0-x64.msi"
  end
end

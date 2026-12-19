defmodule CludWeb.FilesLiveTest do
  use CludWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Clud.{Domains, Files, Storage}

  setup %{conn: conn} do
    {:ok, domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    %{conn: conn, user: user} = register_and_log_in_user(%{conn: conn})
    %{conn: conn, user: user, domain: domain}
  end

  defp upload_file(domain, path, body) do
    sha = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)

    {:ok, init} =
      Files.init_upload(domain, %{path: path, size_bytes: byte_size(body), sha256: sha})

    {:ok, %{status: 200}} = Req.put(init.put_url, body: body, decode_body: false)
    {:ok, %{file: file}} = Files.complete_upload(init.upload_id)
    file
  end

  test "admin can configure folder download page, pin files/subfolders, and manage folder share links",
       %{conn: conn, domain: domain} do
    f1 = upload_file(domain, "pellicle/Pellicle-0.1.dmg", "p1")
    f2 = upload_file(domain, "pellicle/1.0.0/Pellicle-1.0.dmg", "p2")

    pellicle = Files.get_folder_by_path(domain, "pellicle")
    sub = Files.get_folder_by_path(domain, "pellicle/1.0.0")

    {:ok, view, _html} = live(conn, ~p"/admin/files/#{domain.id}/pellicle")

    assert has_element?(view, "#current-folder-page-bar")
    assert render(view) =~ "Public Page Off"

    # Open modal and enable public download page
    view |> element("#open-current-folder-page") |> render_click()
    assert has_element?(view, "#folder-page-modal")

    view
    |> form("#folder-page-form", %{
      "folder_id" => pellicle.id,
      "page_enabled" => "true",
      "page_title" => "Pellicle App",
      "page_description" => "Official releases"
    })
    |> render_submit()

    html = render(view)
    assert html =~ "Download page settings saved."
    assert html =~ "Public Page Live"

    # Create and revoke a folder share link
    view
    |> form("#folder-share-link-form", %{
      "folder_id" => pellicle.id,
      "label" => "Beta testers",
      "expires_in" => "7d"
    })
    |> render_submit()

    assert render(view) =~ "Folder link created."
    assert render(view) =~ "Beta testers"

    [link] = Files.get_folder!(pellicle.id).folder_share_links

    view
    |> element("button[phx-click='revoke_folder_share_link'][phx-value-id='#{link.id}']")
    |> render_click()

    assert render(view) =~ "Link revoked."

    view |> element("button[phx-click='close_folder_page']") |> render_click()
    refute has_element?(view, "#folder-page-modal")

    # Pin and unpin file & subfolder
    view |> element("#pin-file-#{f1.id}") |> render_click()
    assert Files.get_folder!(pellicle.id).pinned_file_id == f1.id
    assert render(view) =~ "Pinned"

    view |> element("#pin-subfolder-#{sub.id}") |> render_click()
    assert Files.get_folder!(pellicle.id).pinned_subfolder_id == sub.id
    assert Files.get_folder!(pellicle.id).pinned_file_id == nil

    view |> element("#pin-subfolder-#{sub.id}") |> render_click()
    assert Files.get_folder!(pellicle.id).pinned_subfolder_id == nil

    Storage.delete_object(f1.s3_key)
    Storage.delete_object(f2.s3_key)
  end

  test "admin can toggle app_builds mode on a folder download page", %{
    conn: conn,
    domain: domain
  } do
    {:ok, folder} = Files.create_folder(domain, "desktop-app")

    {:ok, view, _html} = live(conn, ~p"/admin/files/#{domain.id}/desktop-app")
    refute has_element?(view, "#current-folder-app-builds-badge")

    view |> element("#open-current-folder-page") |> render_click()
    assert has_element?(view, "#folder-app-builds-checkbox")

    view
    |> form("#folder-page-form", %{
      "folder_id" => folder.id,
      "page_enabled" => "true",
      "app_builds" => "true",
      "page_title" => "Desktop App"
    })
    |> render_submit()

    assert has_element?(view, "#current-folder-app-builds-badge")
    assert Files.get_folder!(folder.id).app_builds == true
  end
end

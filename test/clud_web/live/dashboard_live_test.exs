defmodule CludWeb.DashboardLiveTest do
  use CludWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  alias Clud.Domains

  setup %{conn: conn} do
    {:ok, _domain} =
      Domains.create_domain(%{
        host: "files.example.com",
        root_prefix: "files-example-com",
        is_primary: true
      })

    register_and_log_in_user(%{conn: conn})
  end

  test "unauthenticated user is redirected to /login" do
    assert {:error, {:redirect, %{to: "/login"}}} = live(build_conn(), ~p"/admin")
  end

  test "login page does not expose a default email placeholder" do
    {:ok, view, _html} = live(build_conn(), ~p"/login")
    refute has_element?(view, "#user_email[placeholder]")
  end

  test "authenticated user can view dashboard, manage domains, folders, API tokens, and settings inline without toasts",
       %{
         conn: conn
       } do
    {:ok, view, html} = live(conn, ~p"/admin")
    assert html =~ "Live Server Dashboard"
    assert html =~ "files.example.com"
    assert has_element?(view, "a[href='/admin/files']")
    refute has_element?(view, "#flash-group")

    # Domains page
    {:ok, domains_view, _html} = live(conn, ~p"/admin/domains")

    domains_view
    |> form("form[phx-submit='create_domain']", %{
      "domain" => %{"host" => "assets.example.com", "root_prefix" => "assets-example-com"}
    })
    |> render_submit()

    domains_html = render(domains_view)
    assert domains_html =~ "assets.example.com"
    assert domains_html =~ "Added assets.example.com"

    # Files page folder creation
    {:ok, files_view, _html} = live(conn, ~p"/admin/files")

    files_view
    |> form("form[phx-submit='create_folder']", %{"name" => "artifacts"})
    |> render_submit()

    files_html = render(files_view)
    assert files_html =~ "artifacts/"
    assert files_html =~ "Created artifacts/"

    # Tokens page
    {:ok, tokens_view, _html} = live(conn, ~p"/admin/tokens")

    tokens_view
    |> form("form[phx-submit='create_token']", %{
      "name" => "Claude Code",
      "domain_id" => "",
      "folder_prefix" => "llm",
      "expires_in" => "30d"
    })
    |> render_submit()

    tokens_html = render(tokens_view)
    assert tokens_html =~ "clud_"
    assert tokens_html =~ "Created Claude Code"

    # Settings page inline status + password manager attributes
    {:ok, settings_view, settings_html} = live(conn, ~p"/admin/settings")
    assert settings_html =~ ~s(autocomplete="new-password")

    settings_view
    |> form("#change-password-form", %{
      "current_password" => "super-secret-password",
      "user" => %{
        "password" => "updated-secret-password",
        "password_confirmation" => "updated-secret-password"
      }
    })
    |> render_submit()

    assert render(settings_view) =~ "Password updated. Other sessions signed out."
  end
end

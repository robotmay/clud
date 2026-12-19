defmodule CludWeb.Router do
  use CludWeb, :router

  import CludWeb.Plugs.UserAuth
  import Phoenix.LiveDashboard.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CludWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug CludWeb.Plugs.DomainResolver
    plug :fetch_current_user
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug CludWeb.Plugs.DomainResolver
    plug CludWeb.Plugs.ApiAuth
  end

  pipeline :raw_stream do
    plug CludWeb.Plugs.DomainResolver
    plug CludWeb.Plugs.ApiAuth
  end

  pipeline :public_download do
    plug :accepts, ["html", "*/*"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :put_download_security_headers
    plug :put_root_layout, html: {CludWeb.Layouts, :root}
    plug CludWeb.Plugs.DomainResolver
  end

  defp put_download_security_headers(conn, _opts) do
    conn
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "no-store")
  end

  # Healthcheck & CLI installer
  scope "/", CludWeb do
    get "/health", HealthController, :index
    get "/cli/clud-upload", CliController, :download
  end

  # Public auth routes (no magic links)
  scope "/", CludWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    live_session :redirect_if_user_is_authenticated,
      on_mount: [{CludWeb.Plugs.UserAuth, :redirect_if_user_is_authenticated}] do
      live "/login", UserLoginLive, :new
    end

    post "/login", UserSessionController, :create
  end

  scope "/", CludWeb do
    pipe_through [:browser]

    get "/", PageController, :home
    delete "/logout", UserSessionController, :delete
  end

  # Protected admin LiveView routes
  scope "/admin", CludWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_dashboard "/beam", metrics: CludWeb.Telemetry

    live_session :require_authenticated_user,
      on_mount: [{CludWeb.Plugs.UserAuth, :ensure_authenticated}] do
      live "/", DashboardLive, :index
      live "/files", FilesLive, :index
      live "/files/:domain_id", FilesLive, :domain
      live "/files/:domain_id/*path", FilesLive, :folder
      live "/domains", DomainsLive, :index
      live "/tokens", TokensLive, :index
      live "/settings", SettingsLive, :index
    end
  end

  # Streaming one-shot upload endpoint (bypasses Plug.Parsers body buffering)
  scope "/api/v1", CludWeb.Api.V1 do
    pipe_through :raw_stream

    put "/files/*path", FileController, :stream_put
  end

  # JSON REST API
  scope "/api/v1", CludWeb.Api.V1 do
    pipe_through :api

    post "/uploads/init", UploadController, :init
    post "/uploads/:id/parts", UploadController, :parts
    post "/uploads/:id/complete", UploadController, :complete
    delete "/uploads/:id", UploadController, :abort

    get "/files", FileController, :index
    get "/files/*path", FileController, :show_or_list
    delete "/files/*path", FileController, :delete
    post "/files/:id/links", FileController, :create_link
    delete "/links/:id", FileController, :revoke_link

    get "/folders/*path", FolderController, :show
    patch "/folders/*path", FolderController, :update
    post "/folders/:id/links", FolderController, :create_link
    delete "/folder-links/:id", FolderController, :revoke_link

    get "/stats", FileController, :stats
  end

  # Secure download links (/d/<token>), folder pages (/s/<token>), and public direct paths
  scope "/", CludWeb do
    pipe_through :public_download

    get "/d/:token", DownloadController, :show
    post "/d/:token", DownloadController, :unlock
    get "/d/:token/:filename", DownloadController, :show

    get "/s/:token", FolderDownloadController, :show_share
    post "/s/:token", FolderDownloadController, :unlock_share
    get "/s/:token/latest", FolderDownloadController, :download_share_latest
    get "/s/:token/file/:file_id", FolderDownloadController, :download_share_file
    get "/s/:token/file/:file_id/:filename", FolderDownloadController, :download_share_file

    get "/f/*path", DownloadController, :direct_public
    get "/*path", DownloadController, :direct_public
  end
end

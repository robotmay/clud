defmodule CludWeb.Plugs.ApiAuth do
  @moduledoc """
  Authenticates API requests using `Authorization: Bearer <token>`, or falls back to
  an authenticated browser admin session (with CSRF verification) for LiveView UI uploads.
  """

  import Plug.Conn
  import Phoenix.Controller

  alias Clud.Accounts
  alias CludWeb.Plugs.UserAuth

  def init(opts), do: opts

  def call(conn, _opts) do
    case bearer_token(conn) do
      {:ok, raw_token} ->
        case Accounts.authenticate_api_token(raw_token) do
          {:ok, api_token} ->
            conn
            |> assign(:api_token, api_token)
            |> assign(:api_user, api_token.user)

          {:error, _} ->
            unauthorized(conn)
        end

      :none ->
        authenticate_browser_session(conn)
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token | _] -> {:ok, String.trim(token)}
      ["bearer " <> token | _] -> {:ok, String.trim(token)}
      _ -> :none
    end
  end

  defp authenticate_browser_session(conn) do
    conn =
      conn
      |> fetch_session()
      |> UserAuth.fetch_current_user([])

    if conn.assigns[:current_user] && valid_csrf?(conn) do
      conn
      |> assign(:api_token, nil)
      |> assign(:api_user, conn.assigns.current_user)
    else
      unauthorized(conn)
    end
  end

  defp valid_csrf?(conn) do
    if conn.method in ["GET", "HEAD"] do
      true
    else
      opts = Plug.CSRFProtection.init([])

      try do
        Plug.CSRFProtection.call(conn, opts)
        true
      rescue
        Plug.CSRFProtection.InvalidCSRFTokenError -> false
      end
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_status(:unauthorized)
    |> json(%{
      error: "unauthorized",
      message: "Valid Bearer API token or authenticated session required."
    })
    |> halt()
  end
end

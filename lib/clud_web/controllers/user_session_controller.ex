defmodule CludWeb.UserSessionController do
  use CludWeb, :controller

  alias Clud.Accounts
  alias CludWeb.{ClientIP, RateLimiter}
  alias CludWeb.Plugs.UserAuth

  def create(conn, %{"user" => user_params}) do
    %{"email" => email, "password" => password} = user_params
    ip = ClientIP.get(conn)
    norm_email = email |> to_string() |> String.trim() |> String.downcase()

    ip_check = RateLimiter.check({:login_ip, ip}, 10, 300)
    email_check = RateLimiter.check({:login_email, norm_email}, 10, 300)

    case {ip_check, email_check} do
      {{:deny, ip_count}, _} ->
        conn
        |> maybe_taint_ip(ip_count > 20, "clud_login_bruteforce")
        |> put_status(:too_many_requests)
        |> put_flash(:error, "Too many login attempts. Please wait a few minutes and try again.")
        |> redirect(to: ~p"/login")

      {_, {:deny, _}} ->
        conn
        |> put_status(:too_many_requests)
        |> put_flash(
          :error,
          "Too many login attempts for this account. Please wait a few minutes."
        )
        |> redirect(to: ~p"/login")

      _ ->
        if user = Accounts.get_user_by_email_and_password(email, password) do
          UserAuth.log_in_user(conn, user, user_params)
        else
          conn
          |> put_flash(:error, "Invalid email or password.")
          |> redirect(to: ~p"/login")
        end
    end
  end

  def delete(conn, _params) do
    UserAuth.log_out_user(conn)
  end

  defp maybe_taint_ip(conn, true, reason), do: put_resp_header(conn, "x-edge-taint", reason)
  defp maybe_taint_ip(conn, false, _reason), do: conn
end

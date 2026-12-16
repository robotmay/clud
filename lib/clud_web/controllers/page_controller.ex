defmodule CludWeb.PageController do
  use CludWeb, :controller

  def home(conn, _params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: ~p"/admin")
    else
      redirect(conn, to: ~p"/login")
    end
  end
end

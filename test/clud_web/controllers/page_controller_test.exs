defmodule CludWeb.PageControllerTest do
  use CludWeb.ConnCase

  test "GET / redirects to /login when unauthenticated", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/login"
  end

  test "GET /health returns 200 OK", %{conn: conn} do
    conn = get(conn, ~p"/health")
    body = json_response(conn, 200)
    assert body["status"] == "ok"
  end

  test "GET /cli/clud-upload serves python script", %{conn: conn} do
    conn = get(conn, ~p"/cli/clud-upload")
    assert response(conn, 200) =~ "clud-upload"
  end
end

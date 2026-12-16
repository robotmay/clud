defmodule CludWeb.CliController do
  use CludWeb, :controller

  def download(conn, _params) do
    path = Application.app_dir(:clud, "priv/static/cli/clud-upload")

    if File.exists?(path) do
      conn
      |> put_resp_content_type("text/x-python")
      |> put_resp_header("content-disposition", ~s(inline; filename="clud-upload"))
      |> send_file(200, path)
    else
      send_resp(conn, 404, "CLI script not found")
    end
  end
end

defmodule CludWeb.ClientIP do
  @moduledoc """
  Extracts the authoritative client IP address, preferring `x-real-ip` set by your reverse proxy.
  """

  import Plug.Conn

  def get(conn) do
    case get_req_header(conn, "x-real-ip") do
      [ip | _] when byte_size(ip) > 0 ->
        String.trim(ip)

      _ ->
        conn.remote_ip |> :inet.ntoa() |> to_string()
    end
  end
end

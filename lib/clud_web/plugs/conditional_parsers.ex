defmodule CludWeb.Plugs.ConditionalParsers do
  @moduledoc """
  Runs `Plug.Parsers` for normal requests while bypassing body buffering on streaming
  `PUT /api/v1/files/*path` uploads so files of arbitrary size stream straight to S3.
  """

  @behaviour Plug

  @impl true
  def init(opts) do
    Plug.Parsers.init(opts)
  end

  @impl true
  def call(%Plug.Conn{method: "PUT", path_info: ["api", "v1", "files", _ | _]} = conn, _opts) do
    conn
  end

  def call(conn, opts) do
    Plug.Parsers.call(conn, opts)
  end
end

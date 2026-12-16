defmodule CludWeb.HealthController do
  use CludWeb, :controller

  alias Clud.Repo
  alias Clud.Storage

  def index(conn, _params) do
    case Ecto.Adapters.SQL.query(Repo, "SELECT 1", []) do
      {:ok, _} ->
        json(conn, %{
          status: "ok",
          storage_configured: Storage.configured?()
        })

      {:error, reason} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{status: "error", reason: inspect(reason)})
    end
  end
end

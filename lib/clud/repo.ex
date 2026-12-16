defmodule Clud.Repo do
  use Ecto.Repo,
    otp_app: :clud,
    adapter: Ecto.Adapters.Postgres
end

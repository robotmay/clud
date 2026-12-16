defmodule Clud.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        CludWeb.Telemetry,
        Clud.Repo,
        {DNSCluster, query: Application.get_env(:clud, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Clud.PubSub},
        minio_child(),
        Clud.Domains.Cache,
        {Oban, Application.fetch_env!(:clud, Oban)},
        CludWeb.RateLimiter,
        boot_seed_child(),
        CludWeb.Endpoint
      ]
      |> Enum.reject(&is_nil/1)

    opts = [strategy: :one_for_one, name: Clud.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp minio_child do
    if Application.get_env(:clud, :storage, []) |> Keyword.get(:start_local_minio, false) do
      Clud.Dev.MinioServer
    end
  end

  defp boot_seed_child do
    unless Application.get_env(:clud, :skip_boot_seed, false) do
      {Task, &seed_on_boot/0}
    end
  end

  defp seed_on_boot do
    # Ensure default domain and bootstrap admin exist without blocking boot during mix ecto.migrate
    try do
      Clud.Domains.ensure_default_domain!()
      Clud.Accounts.ensure_bootstrap_admin!()
      Clud.Domains.Cache.refresh()
    rescue
      _ -> :ok
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    CludWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end

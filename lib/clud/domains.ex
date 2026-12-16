defmodule Clud.Domains do
  @moduledoc """
  Multi-domain namespace management. Each domain maps a hostname (e.g. `files.example.com`)
  to a top-level S3 root prefix (`files.example.com/...`) and separate folder hierarchy.
  """

  import Ecto.Query, warn: false
  alias Clud.Domains.{Cache, Domain}
  alias Clud.Repo

  def list_domains do
    Repo.all(from d in Domain, order_by: [desc: d.is_primary, asc: d.host])
  end

  def list_enabled_domains do
    Repo.all(
      from d in Domain, where: d.enabled == true, order_by: [desc: d.is_primary, asc: d.host]
    )
  end

  def get_domain(id), do: Repo.get(Domain, id)
  def get_domain!(id), do: Repo.get!(Domain, id)

  def get_domain_by_host(host) when is_binary(host) do
    normalized = normalize_host(host)
    Repo.one(from d in Domain, where: fragment("lower(?)", d.host) == ^normalized)
  end

  def get_primary_domain do
    Repo.one(from d in Domain, where: d.is_primary == true and d.enabled == true, limit: 1) ||
      Repo.one(
        from d in Domain, where: d.enabled == true, order_by: [asc: d.inserted_at], limit: 1
      )
  end

  def resolve_domain(nil), do: get_primary_domain()
  def resolve_domain(""), do: get_primary_domain()

  def resolve_domain(host) when is_binary(host) do
    Cache.lookup(host)
  end

  def create_domain(attrs) do
    result =
      Repo.transaction(fn ->
        changeset = Domain.changeset(%Domain{}, attrs)

        case Repo.insert(changeset) do
          {:ok, domain} ->
            if domain.is_primary do
              from(d in Domain, where: d.id != ^domain.id)
              |> Repo.update_all(set: [is_primary: false])
            end

            domain

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    with {:ok, _} <- result do
      Cache.refresh()
      Clud.Storage.sync_bucket_cors()
    end

    result
  end

  def update_domain(%Domain{} = domain, attrs) do
    result =
      Repo.transaction(fn ->
        changeset = Domain.changeset(domain, attrs)

        case Repo.update(changeset) do
          {:ok, updated} ->
            if updated.is_primary do
              from(d in Domain, where: d.id != ^updated.id)
              |> Repo.update_all(set: [is_primary: false])
            end

            updated

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    with {:ok, _} <- result do
      Cache.refresh()
      Clud.Storage.sync_bucket_cors()
    end

    result
  end

  def delete_domain(%Domain{} = domain) do
    cond do
      domain.is_primary ->
        {:error, :cannot_delete_primary}

      Repo.aggregate(Domain, :count) <= 1 ->
        {:error, :last_domain}

      true ->
        res = Repo.delete(domain)
        Cache.refresh()
        res
    end
  end

  def change_domain(%Domain{} = domain, attrs \\ %{}) do
    Domain.changeset(domain, attrs)
  end

  def ensure_default_domain! do
    if Repo.aggregate(Domain, :count) == 0 do
      host =
        Application.get_env(:clud, :primary_host) ||
          System.get_env("PHX_HOST") ||
          "localhost"

      clean_host = normalize_host(host)

      case create_domain(%{
             host: clean_host,
             root_prefix: clean_host,
             label: clean_host,
             is_primary: true,
             default_public: false,
             enabled: true
           }) do
        {:ok, domain} -> {:ok, domain}
        {:error, _} -> :ok
      end
    else
      :ok
    end
  end

  def normalize_host(host) when is_binary(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> String.trim_trailing(".")
    |> String.split(":", parts: 2)
    |> hd()
  end
end

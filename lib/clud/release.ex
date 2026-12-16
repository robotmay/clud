defmodule Clud.Release do
  @moduledoc """
  Release tasks for running migrations, seeding defaults, and provisioning S3 bucket settings.
  """

  require Logger

  @app :clud

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    seed_defaults()
    maybe_provision_bucket()
  end

  def seed_defaults do
    load_app()

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Clud.Repo, fn _repo ->
        Clud.Domains.ensure_default_domain!()
        Clud.Accounts.ensure_bootstrap_admin!()
        Clud.Accounts.maybe_reset_admin_from_env!()
      end)

    :ok
  end

  def reset_password(email, new_password) do
    load_app()

    {:ok, result, _} =
      Ecto.Migrator.with_repo(Clud.Repo, fn _repo ->
        Clud.Accounts.reset_user_password(email, new_password)
      end)

    result
  end

  def provision_bucket do
    load_app()
    {:ok, _} = Application.ensure_all_started(:req)
    Clud.Storage.provision_bucket!()
  end

  defp maybe_provision_bucket do
    if Clud.Storage.configured?() do
      try do
        {:ok, _} = Application.ensure_all_started(:req)
        Clud.Storage.provision_bucket!()
      rescue
        e ->
          Logger.warning("[Clud.Release] S3 bucket provisioning skipped: #{Exception.message(e)}")
      catch
        kind, reason ->
          Logger.warning(
            "[Clud.Release] S3 bucket provisioning skipped (#{inspect(kind)}): #{inspect(reason)}"
          )
      end
    end
  end

  def create_user(email, password) do
    load_app()

    {:ok, result, _} =
      Ecto.Migrator.with_repo(Clud.Repo, fn _repo ->
        Clud.Accounts.register_user(%{email: email, password: password})
      end)

    result
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end

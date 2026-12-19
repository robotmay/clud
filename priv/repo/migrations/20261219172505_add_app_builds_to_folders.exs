defmodule Clud.Repo.Migrations.AddAppBuildsToFolders do
  use Ecto.Migration

  def change do
    alter table(:folders) do
      add :app_builds, :boolean, null: false, default: false
    end
  end
end

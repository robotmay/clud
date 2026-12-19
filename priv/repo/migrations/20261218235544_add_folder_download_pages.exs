defmodule Clud.Repo.Migrations.AddFolderDownloadPages do
  use Ecto.Migration

  def change do
    alter table(:folders) do
      add :page_enabled, :boolean, null: false, default: false
      add :page_title, :string
      add :page_description, :text
      add :pinned_file_id, references(:stored_files, type: :binary_id, on_delete: :nilify_all)
      add :pinned_subfolder_id, references(:folders, type: :binary_id, on_delete: :nilify_all)
    end

    create table(:folder_share_links, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :folder_id, references(:folders, type: :binary_id, on_delete: :delete_all), null: false
      add :created_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :token, :string, null: false
      add :label, :string
      add :password_hash, :string
      add :expires_at, :utc_datetime
      add :max_downloads, :integer
      add :download_count, :integer, null: false, default: 0
      add :last_used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:folder_share_links, [:token])
    create index(:folder_share_links, [:folder_id])

    alter table(:download_events) do
      add :folder_share_link_id,
          references(:folder_share_links, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:download_events, [:folder_share_link_id])
  end
end

defmodule Clud.Repo.Migrations.CreateInitialSchema do
  use Ecto.Migration

  def change do
    execute("CREATE EXTENSION IF NOT EXISTS citext", "DROP EXTENSION IF EXISTS citext")

    create table(:users, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :email, :citext, null: false
      add :hashed_password, :string, null: false
      add :role, :string, null: false, default: "admin"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])

    create table(:users_tokens, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :token, :binary, null: false
      add :context, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:users_tokens, [:user_id])
    create unique_index(:users_tokens, [:context, :token])

    create table(:domains, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :host, :string, null: false
      add :root_prefix, :string, null: false
      add :label, :string, null: false
      add :is_primary, :boolean, null: false, default: false
      add :default_public, :boolean, null: false, default: false
      add :default_ttl_seconds, :integer
      add :enabled, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:domains, ["lower(host)"], name: :domains_lower_host_index)
    create unique_index(:domains, [:root_prefix])

    create table(:api_tokens, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :token_prefix, :string, null: false
      add :token_hash, :binary, null: false
      add :domain_id, references(:domains, type: :binary_id, on_delete: :nilify_all)
      add :folder_prefix, :string
      add :scopes, {:array, :string}, null: false, default: ["upload", "read", "delete"]
      add :expires_at, :utc_datetime
      add :last_used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:api_tokens, [:token_hash])
    create index(:api_tokens, [:user_id])

    create table(:folders, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :domain_id, references(:domains, type: :binary_id, on_delete: :delete_all), null: false
      add :parent_id, references(:folders, type: :binary_id, on_delete: :delete_all)
      add :name, :string, null: false
      add :path, :string, null: false
      add :is_public, :boolean, null: false, default: false
      add :default_ttl_seconds, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:folders, [:domain_id, :path])
    create index(:folders, [:domain_id, :parent_id])

    create table(:stored_files, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :domain_id, references(:domains, type: :binary_id, on_delete: :delete_all), null: false
      add :folder_id, references(:folders, type: :binary_id, on_delete: :delete_all)
      add :uploaded_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :api_token_id, references(:api_tokens, type: :binary_id, on_delete: :nilify_all)
      add :filename, :string, null: false
      add :path, :string, null: false
      add :s3_key, :string, null: false
      add :size_bytes, :bigint, null: false
      add :content_type, :string, null: false, default: "application/octet-stream"
      add :sha256, :string, null: false
      add :sha256_verified, :boolean, null: false, default: false
      add :upload_status, :string, null: false, default: "pending"
      add :s3_upload_id, :string
      add :is_public, :boolean, null: false, default: false
      add :expires_at, :utc_datetime
      add :download_count, :bigint, null: false, default: 0
      add :bytes_served, :bigint, null: false, default: 0
      add :last_downloaded_at, :utc_datetime
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:stored_files, [:s3_key])

    create unique_index(:stored_files, [:domain_id, :path],
             where: "upload_status IN ('ready', 'verifying')",
             name: :stored_files_active_domain_path_index
           )

    create index(:stored_files, [:upload_status, :expires_at])
    create index(:stored_files, [:domain_id, :folder_id, :upload_status])

    create table(:share_links, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :stored_file_id, references(:stored_files, type: :binary_id, on_delete: :delete_all),
        null: false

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

    create unique_index(:share_links, [:token])
    create index(:share_links, [:stored_file_id])

    create table(:download_events, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :stored_file_id, references(:stored_files, type: :binary_id, on_delete: :delete_all),
        null: false

      add :share_link_id, references(:share_links, type: :binary_id, on_delete: :nilify_all)
      add :domain_id, references(:domains, type: :binary_id, on_delete: :delete_all), null: false
      add :bytes_sent, :bigint, null: false, default: 0
      add :access_type, :string, null: false
      add :client_ip, :string
      add :user_agent, :string
      add :referer, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:download_events, [:inserted_at])
    create index(:download_events, [:domain_id, :inserted_at])
    create index(:download_events, [:stored_file_id, :inserted_at])
  end
end

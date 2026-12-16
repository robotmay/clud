defmodule Clud.Files.StoredFile do
  @moduledoc """
  Tracks an uploaded file stored in S3, its integrity hash, expiry, and usage stats.
  """

  use Clud.Schema
  import Ecto.Changeset

  @statuses ~w(pending verifying ready failed expired deleted)

  schema "stored_files" do
    field :filename, :string
    field :path, :string
    field :s3_key, :string
    field :size_bytes, :integer
    field :content_type, :string, default: "application/octet-stream"
    field :sha256, :string
    field :sha256_verified, :boolean, default: false
    field :upload_status, :string, default: "pending"
    field :s3_upload_id, :string
    field :is_public, :boolean, default: false
    field :expires_at, :utc_datetime
    field :download_count, :integer, default: 0
    field :bytes_served, :integer, default: 0
    field :last_downloaded_at, :utc_datetime
    field :metadata, :map, default: %{}

    belongs_to :domain, Clud.Domains.Domain
    belongs_to :folder, Clud.Files.Folder
    belongs_to :uploaded_by, Clud.Accounts.User
    belongs_to :api_token, Clud.Accounts.ApiToken
    has_many :share_links, Clud.Files.ShareLink
    has_many :download_events, Clud.Files.DownloadEvent

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def changeset(stored_file, attrs) do
    stored_file
    |> cast(attrs, [
      :domain_id,
      :folder_id,
      :uploaded_by_id,
      :api_token_id,
      :filename,
      :path,
      :s3_key,
      :size_bytes,
      :content_type,
      :sha256,
      :sha256_verified,
      :upload_status,
      :s3_upload_id,
      :is_public,
      :expires_at,
      :metadata
    ])
    |> update_change(:sha256, fn
      nil -> nil
      val -> val |> to_string() |> String.trim() |> String.downcase()
    end)
    |> validate_required([:domain_id, :filename, :path, :s3_key, :size_bytes, :sha256])
    |> validate_number(:size_bytes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 5_497_558_138_880
    )
    |> validate_format(:sha256, ~r/^[a-f0-9]{64}$/, message: "must be a 64-character hex SHA-256")
    |> validate_inclusion(:upload_status, @statuses)
    |> unique_constraint(:s3_key)
    |> unique_constraint(:path, name: :stored_files_active_domain_path_index)
  end
end

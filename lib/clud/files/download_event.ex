defmodule Clud.Files.DownloadEvent do
  @moduledoc """
  Immutable download audit & bandwidth event for live stats.
  """

  use Clud.Schema

  schema "download_events" do
    field :bytes_sent, :integer, default: 0
    field :access_type, :string
    field :client_ip, :string
    field :user_agent, :string
    field :referer, :string

    belongs_to :stored_file, Clud.Files.StoredFile
    belongs_to :share_link, Clud.Files.ShareLink
    belongs_to :folder_share_link, Clud.Files.FolderShareLink
    belongs_to :domain, Clud.Domains.Domain

    timestamps(type: :utc_datetime, updated_at: false)
  end
end

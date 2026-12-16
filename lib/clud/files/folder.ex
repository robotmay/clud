defmodule Clud.Files.Folder do
  @moduledoc """
  Hierarchical FTP-like folder within a domain namespace.
  """

  use Clud.Schema
  import Ecto.Changeset

  schema "folders" do
    field :name, :string
    field :path, :string
    field :is_public, :boolean, default: false
    field :default_ttl_seconds, :integer

    belongs_to :domain, Clud.Domains.Domain
    belongs_to :parent, Clud.Files.Folder
    has_many :children, Clud.Files.Folder, foreign_key: :parent_id
    has_many :stored_files, Clud.Files.StoredFile

    timestamps(type: :utc_datetime)
  end

  def changeset(folder, attrs) do
    folder
    |> cast(attrs, [:domain_id, :parent_id, :name, :path, :is_public, :default_ttl_seconds])
    |> validate_required([:domain_id, :name, :path])
    |> validate_number(:default_ttl_seconds, greater_than: 0)
    |> unique_constraint(:path, name: :folders_domain_id_path_index)
  end
end

defmodule Clud.Files.Folder do
  @moduledoc """
  Hierarchical FTP-like folder within a domain namespace.
  """

  use Clud.Schema
  import Ecto.Changeset

  @reserved_top_segments ~w(admin api assets cli d f health login logout s)

  schema "folders" do
    field :name, :string
    field :path, :string
    field :is_public, :boolean, default: false
    field :default_ttl_seconds, :integer
    field :page_enabled, :boolean, default: false
    field :app_builds, :boolean, default: false
    field :page_title, :string
    field :page_description, :string

    belongs_to :domain, Clud.Domains.Domain
    belongs_to :parent, Clud.Files.Folder
    belongs_to :pinned_file, Clud.Files.StoredFile
    belongs_to :pinned_subfolder, Clud.Files.Folder
    has_many :children, Clud.Files.Folder, foreign_key: :parent_id
    has_many :stored_files, Clud.Files.StoredFile
    has_many :folder_share_links, Clud.Files.FolderShareLink

    timestamps(type: :utc_datetime)
  end

  def reserved_top_segments, do: @reserved_top_segments

  def reserved_top_segment?(path) when is_binary(path) do
    case path |> String.trim("/") |> String.split("/", parts: 2) do
      [first | _] when first != "" -> String.downcase(first) in @reserved_top_segments
      _ -> false
    end
  end

  def reserved_top_segment?(_), do: false

  def changeset(folder, attrs) do
    folder
    |> cast(attrs, [:domain_id, :parent_id, :name, :path, :is_public, :default_ttl_seconds])
    |> validate_required([:domain_id, :name, :path])
    |> validate_number(:default_ttl_seconds, greater_than: 0)
    |> unique_constraint(:path, name: :folders_domain_id_path_index)
  end

  def page_changeset(folder, attrs) do
    folder
    |> cast(attrs, [
      :page_enabled,
      :app_builds,
      :page_title,
      :page_description,
      :pinned_file_id,
      :pinned_subfolder_id
    ])
    |> normalize_blank_to_nil(:page_title)
    |> normalize_blank_to_nil(:page_description)
    |> validate_length(:page_title, max: 120)
    |> validate_length(:page_description, max: 4000)
    |> validate_reserved_path()
    |> validate_pin_exclusivity()
  end

  defp normalize_blank_to_nil(changeset, field) do
    case get_change(changeset, field) do
      nil ->
        changeset

      val when is_binary(val) ->
        trimmed = String.trim(val)
        put_change(changeset, field, if(trimmed == "", do: nil, else: trimmed))

      _ ->
        changeset
    end
  end

  defp validate_reserved_path(changeset) do
    if get_field(changeset, :page_enabled) == true and
         reserved_top_segment?(get_field(changeset, :path)) do
      add_error(
        changeset,
        :page_enabled,
        "cannot enable public vanity URL for reserved path prefix; use a folder share link instead"
      )
    else
      changeset
    end
  end

  defp validate_pin_exclusivity(changeset) do
    if not is_nil(get_field(changeset, :pinned_file_id)) and
         not is_nil(get_field(changeset, :pinned_subfolder_id)) do
      add_error(changeset, :pinned_file_id, "cannot pin both a file and a subfolder")
    else
      changeset
    end
  end
end

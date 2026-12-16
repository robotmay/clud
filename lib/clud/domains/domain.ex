defmodule Clud.Domains.Domain do
  @moduledoc """
  Represents a configured hostname (e.g. `files.example.com`) acting as a parent folder namespace in S3.
  """

  use Clud.Schema
  import Ecto.Changeset

  schema "domains" do
    field :host, :string
    field :root_prefix, :string
    field :label, :string
    field :is_primary, :boolean, default: false
    field :default_public, :boolean, default: false
    field :default_ttl_seconds, :integer
    field :enabled, :boolean, default: true

    has_many :folders, Clud.Files.Folder
    has_many :stored_files, Clud.Files.StoredFile

    timestamps(type: :utc_datetime)
  end

  def changeset(domain, attrs) do
    domain
    |> cast(attrs, [
      :host,
      :root_prefix,
      :label,
      :is_primary,
      :default_public,
      :default_ttl_seconds,
      :enabled
    ])
    |> normalize_fields()
    |> validate_required([:host, :root_prefix, :label])
    |> validate_format(:host, ~r/^[a-z0-9](?:[a-z0-9\-\.]*[a-z0-9])?(?::\d+)?$/,
      message: "must be a valid hostname"
    )
    |> validate_format(:root_prefix, ~r/^[a-zA-Z0-9._\-]+$/,
      message: "must be a safe S3 prefix segment (letters, numbers, dots, hyphens, underscores)"
    )
    |> validate_number(:default_ttl_seconds, greater_than: 0)
    |> unique_constraint(:host, name: :domains_lower_host_index)
    |> unique_constraint(:root_prefix)
  end

  defp normalize_fields(changeset) do
    host =
      case get_change(changeset, :host) do
        nil -> nil
        val -> val |> String.trim() |> String.downcase() |> String.trim_trailing(".")
      end

    changeset = if host, do: put_change(changeset, :host, host), else: changeset

    changeset =
      if get_field(changeset, :root_prefix) in [nil, ""] and host do
        safe_prefix = Regex.replace(~r/[^a-zA-Z0-9._\-]/, host, "-")
        put_change(changeset, :root_prefix, safe_prefix)
      else
        update_change(changeset, :root_prefix, fn
          nil -> nil
          val -> val |> String.trim() |> String.trim("/")
        end)
      end

    if get_field(changeset, :label) in [nil, ""] and host do
      put_change(changeset, :label, host)
    else
      update_change(changeset, :label, fn
        nil -> nil
        val -> String.trim(val)
      end)
    end
  end
end

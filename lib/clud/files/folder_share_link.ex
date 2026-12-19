defmodule Clud.Files.FolderShareLink do
  @moduledoc """
  Revocable, optionally expiring / password-protected / download-capped share link for a folder download page.
  """

  use Clud.Schema
  import Ecto.Changeset

  schema "folder_share_links" do
    field :token, :string
    field :label, :string
    field :password, :string, virtual: true, redact: true
    field :password_hash, :string, redact: true
    field :expires_at, :utc_datetime
    field :max_downloads, :integer
    field :download_count, :integer, default: 0
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime

    belongs_to :folder, Clud.Files.Folder
    belongs_to :created_by, Clud.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(link, attrs) do
    link
    |> cast(attrs, [
      :folder_id,
      :created_by_id,
      :token,
      :label,
      :password,
      :password_hash,
      :expires_at,
      :max_downloads
    ])
    |> validate_required([:folder_id, :token])
    |> validate_number(:max_downloads, greater_than: 0)
    |> validate_length(:label, max: 120)
    |> maybe_hash_password()
    |> unique_constraint(:token)
  end

  defp maybe_hash_password(changeset) do
    case {get_change(changeset, :password_hash), get_change(changeset, :password)} do
      {hash, _} when is_binary(hash) and hash != "" ->
        delete_change(changeset, :password)

      {_, pw} when is_binary(pw) and pw != "" ->
        changeset
        |> validate_length(:password, min: 1, max: 72)
        |> put_change(:password_hash, Bcrypt.hash_pwd_salt(pw))
        |> delete_change(:password)

      _ ->
        changeset
    end
  end

  def valid_password?(%__MODULE__{password_hash: nil}, _password), do: true

  def valid_password?(%__MODULE__{password_hash: hash}, password)
      when is_binary(hash) and is_binary(password) do
    Bcrypt.verify_pass(password, hash)
  end

  def valid_password?(_, _), do: false

  def session_fingerprint(%__MODULE__{password_hash: hash}) when is_binary(hash) do
    :crypto.hash(:sha256, hash) |> Base.encode64()
  end

  def session_fingerprint(_), do: nil
end

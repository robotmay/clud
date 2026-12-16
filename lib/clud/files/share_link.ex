defmodule Clud.Files.ShareLink do
  @moduledoc """
  Revocable, optionally expiring / password-protected / download-capped share link for a file.
  """

  use Clud.Schema
  import Ecto.Changeset

  schema "share_links" do
    field :token, :string
    field :label, :string
    field :password, :string, virtual: true, redact: true
    field :password_hash, :string, redact: true
    field :expires_at, :utc_datetime
    field :max_downloads, :integer
    field :download_count, :integer, default: 0
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime

    belongs_to :stored_file, Clud.Files.StoredFile
    belongs_to :created_by, Clud.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(share_link, attrs) do
    share_link
    |> cast(attrs, [
      :stored_file_id,
      :created_by_id,
      :token,
      :label,
      :password,
      :password_hash,
      :expires_at,
      :max_downloads
    ])
    |> validate_required([:stored_file_id, :token])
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
end

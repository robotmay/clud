defmodule Clud.Accounts.ApiToken do
  @moduledoc """
  Bearer API tokens for CLI and LLM file uploads, optionally scoped by domain, folder prefix, and capabilities.
  """

  use Clud.Schema
  import Ecto.Changeset

  @valid_scopes ~w(upload read delete)

  schema "api_tokens" do
    field :name, :string
    field :token_prefix, :string
    field :token_hash, :binary
    field :folder_prefix, :string
    field :scopes, {:array, :string}, default: @valid_scopes
    field :expires_at, :utc_datetime
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime

    belongs_to :user, Clud.Accounts.User
    belongs_to :domain, Clud.Domains.Domain

    timestamps(type: :utc_datetime)
  end

  def valid_scopes, do: @valid_scopes

  def changeset(api_token, attrs) do
    api_token
    |> cast(attrs, [:name, :domain_id, :folder_prefix, :scopes, :expires_at])
    |> validate_required([:name])
    |> update_change(:name, &String.trim/1)
    |> update_change(:folder_prefix, &normalize_prefix/1)
    |> validate_length(:name, min: 1, max: 120)
    |> validate_subset(:scopes, @valid_scopes)
  end

  defp normalize_prefix(nil), do: nil

  defp normalize_prefix(prefix) do
    trimmed = prefix |> to_string() |> String.trim() |> String.trim("/")
    if trimmed == "", do: nil, else: trimmed
  end
end

defmodule Clud.Accounts do
  @moduledoc """
  Manages admin users, session tokens, and scoped API bearer tokens.
  Uses standard email/password authentication without magic links.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Clud.Accounts.{ApiToken, User, UserToken}
  alias Clud.Repo

  def list_users do
    Repo.all(from u in User, order_by: [asc: u.inserted_at])
  end

  def get_user(id), do: Repo.get(User, id)
  def get_user!(id), do: Repo.get!(User, id)

  def get_user_by_email(email) when is_binary(email) do
    normalized = email |> String.trim() |> String.downcase()
    Repo.get_by(User, email: normalized)
  end

  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)
    if User.valid_password?(user, password), do: user
  end

  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  def delete_user(%User{} = user) do
    if Repo.aggregate(User, :count) <= 1 do
      {:error, :last_user}
    else
      Repo.delete(user)
    end
  end

  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs, validate_email: false)
  end

  def update_user_email(user, current_password, attrs) do
    changeset = User.email_changeset(user, attrs)

    if User.valid_password?(user, current_password) do
      Repo.update(changeset)
    else
      {:error, Ecto.Changeset.add_error(changeset, :current_password, "is not valid")}
    end
  end

  def change_user_password(user, attrs \\ %{}) do
    User.password_changeset(user, attrs, hash_password: false)
  end

  def update_user_password(user, current_password, attrs) do
    changeset = User.password_changeset(user, attrs)

    if User.valid_password?(user, current_password) do
      Repo.transaction(fn ->
        case Repo.update(changeset) do
          {:ok, updated_user} ->
            Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["session"]))
            updated_user

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
    else
      {:error, Ecto.Changeset.add_error(changeset, :current_password, "is not valid")}
    end
  end

  def reset_user_password(email, new_password)
      when is_binary(email) and is_binary(new_password) do
    case get_user_by_email(email) do
      nil ->
        {:error, :not_found}

      %User{} = user ->
        changeset =
          User.password_changeset(user, %{
            password: new_password,
            password_confirmation: new_password
          })

        Repo.transaction(fn ->
          case Repo.update(changeset) do
            {:ok, updated_user} ->
              Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["session"]))
              Logger.info("[Clud.Accounts] Reset password for #{updated_user.email}")
              updated_user

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
    end
  end

  def maybe_reset_admin_from_env! do
    email = System.get_env("RESET_ADMIN_EMAIL") |> to_string() |> String.trim()
    password = System.get_env("RESET_ADMIN_PASSWORD") |> to_string() |> String.trim()

    if email != "" and password != "" do
      reset_user_password(email, password)
    else
      :not_requested
    end
  end

  ## Session tokens

  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end

  ## Bootstrap admin

  def ensure_bootstrap_admin! do
    case Application.get_env(:clud, :bootstrap_admin) do
      [email: email, password: password] when is_binary(email) and is_binary(password) ->
        if Repo.aggregate(User, :count) == 0 do
          case register_user(%{email: email, password: password}) do
            {:ok, user} ->
              Logger.info("[Clud.Accounts] Created bootstrap admin user #{user.email}")
              {:ok, user}

            {:error, changeset} ->
              Logger.warning(
                "[Clud.Accounts] Could not create bootstrap admin: #{inspect(changeset.errors)}"
              )

              {:error, changeset}
          end
        else
          :already_seeded
        end

      _ ->
        :not_configured
    end
  end

  ## API Bearer Tokens

  def list_api_tokens(user_id \\ nil) do
    query =
      from t in ApiToken,
        preload: [:domain, :user],
        order_by: [desc: t.inserted_at]

    query = if user_id, do: where(query, [t], t.user_id == ^user_id), else: query
    Repo.all(query)
  end

  def get_api_token!(id), do: Repo.get!(ApiToken, id)

  def create_api_token(%User{} = user, attrs) do
    raw_secret = "clud_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    token_prefix = String.slice(raw_secret, 0, 12)
    token_hash = :crypto.hash(:sha256, raw_secret)

    changeset =
      %ApiToken{
        user_id: user.id,
        token_prefix: token_prefix,
        token_hash: token_hash
      }
      |> ApiToken.changeset(attrs)

    case Repo.insert(changeset) do
      {:ok, api_token} ->
        {:ok, Repo.preload(api_token, [:domain, :user]), raw_secret}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  def authenticate_api_token(raw_token) when is_binary(raw_token) do
    trimmed = String.trim(raw_token)

    if trimmed == "" do
      {:error, :invalid_token}
    else
      hash = :crypto.hash(:sha256, trimmed)
      now = DateTime.utc_now()

      query =
        from t in ApiToken,
          where: t.token_hash == ^hash and is_nil(t.revoked_at),
          where: is_nil(t.expires_at) or t.expires_at > ^now,
          preload: [:user, :domain]

      case Repo.one(query) do
        %ApiToken{} = token ->
          # Touch last_used_at asynchronously / best-effort without blocking request
          from(t in ApiToken, where: t.id == ^token.id)
          |> Repo.update_all(set: [last_used_at: DateTime.truncate(now, :second)])

          {:ok, token}

        nil ->
          {:error, :invalid_token}
      end
    end
  end

  def authenticate_api_token(_), do: {:error, :invalid_token}

  def revoke_api_token(%ApiToken{} = token) do
    token
    |> Ecto.Changeset.change(revoked_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update()
  end

  def token_allows?(%ApiToken{} = token, scope, domain, path \\ nil) when is_binary(scope) do
    has_scope? = scope in (token.scopes || [])

    domain_ok? =
      is_nil(token.domain_id) or (domain != nil and token.domain_id == domain.id)

    path_ok? =
      case {token.folder_prefix, path} do
        {nil, _} ->
          true

        {"", _} ->
          true

        {_prefix, nil} ->
          false

        {prefix, target_path} when is_binary(target_path) ->
          clean_target = String.trim(target_path, "/")

          clean_target == prefix or String.starts_with?(clean_target, prefix <> "/")
      end

    has_scope? and domain_ok? and path_ok?
  end
end

defmodule Clud.AccountsTest do
  use Clud.DataCase, async: true

  alias Clud.{Accounts, Domains}

  test "user registration, email/password authentication, and session tokens" do
    {:ok, user} =
      Accounts.register_user(%{email: "Admin@Example.com", password: "correct-horse-battery"})

    assert user.email == "admin@example.com"

    assert Accounts.get_user_by_email_and_password("admin@example.com", "correct-horse-battery").id ==
             user.id

    assert is_nil(Accounts.get_user_by_email_and_password("admin@example.com", "wrong-password"))

    token = Accounts.generate_user_session_token(user)
    assert Accounts.get_user_by_session_token(token).id == user.id

    :ok = Accounts.delete_user_session_token(token)
    assert is_nil(Accounts.get_user_by_session_token(token))
  end

  test "API token creation, domain/folder scoping, authentication, and revocation" do
    {:ok, user} =
      Accounts.register_user(%{email: "api@example.com", password: "super-secret-password"})

    {:ok, domain_a} =
      Domains.create_domain(%{host: "a.example.com", root_prefix: "a-example-com"})

    {:ok, domain_b} =
      Domains.create_domain(%{host: "b.example.com", root_prefix: "b-example-com"})

    {:ok, api_token, secret} =
      Accounts.create_api_token(user, %{
        name: "LLM Artifacts",
        domain_id: domain_a.id,
        folder_prefix: "llm/artifacts",
        scopes: ["upload", "read"]
      })

    assert String.starts_with?(secret, "clud_")
    assert {:ok, authed} = Accounts.authenticate_api_token(secret)
    assert authed.id == api_token.id

    assert Accounts.token_allows?(authed, "upload", domain_a, "llm/artifacts/report.md")
    refute Accounts.token_allows?(authed, "upload", domain_a, "llm/other/report.md")
    refute Accounts.token_allows?(authed, "delete", domain_a, "llm/artifacts/report.md")
    refute Accounts.token_allows?(authed, "upload", domain_b, "llm/artifacts/report.md")

    {:ok, _} = Accounts.revoke_api_token(api_token)
    assert {:error, :invalid_token} = Accounts.authenticate_api_token(secret)
  end

  test "ensure_bootstrap_admin! seeds once idempotently" do
    orig = Application.get_env(:clud, :bootstrap_admin)

    try do
      Application.put_env(:clud, :bootstrap_admin,
        email: "boot@example.com",
        password: "bootstrap-password"
      )

      assert {:ok, user} = Accounts.ensure_bootstrap_admin!()
      assert user.email == "boot@example.com"
      assert :already_seeded = Accounts.ensure_bootstrap_admin!()
    after
      Application.put_env(:clud, :bootstrap_admin, orig)
    end
  end

  test "reset_user_password/2 updates password and invalidates existing sessions" do
    {:ok, user} =
      Accounts.register_user(%{email: "reset@example.com", password: "initial-password-1"})

    token = Accounts.generate_user_session_token(user)
    assert Accounts.get_user_by_session_token(token).id == user.id

    assert {:ok, _updated} = Accounts.reset_user_password("RESET@example.com", "new-password-2")
    assert is_nil(Accounts.get_user_by_session_token(token))

    assert Accounts.get_user_by_email_and_password("reset@example.com", "new-password-2").id ==
             user.id

    assert is_nil(
             Accounts.get_user_by_email_and_password("reset@example.com", "initial-password-1")
           )
  end
end

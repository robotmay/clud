# Script for populating the database in local development.
Clud.Domains.ensure_default_domain!()

if Clud.Accounts.list_users() == [] do
  {:ok, user} =
    Clud.Accounts.register_user(%{
      email: "admin@example.com",
      password: "clud-dev-password"
    })

  IO.puts("Seeded dev admin: #{user.email} / clud-dev-password")
end

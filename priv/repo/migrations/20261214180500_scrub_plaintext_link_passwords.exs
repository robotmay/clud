defmodule Clud.Repo.Migrations.ScrubPlaintextLinkPasswords do
  use Ecto.Migration

  def up do
    execute(
      "UPDATE stored_files SET metadata = metadata - 'link_password' - 'link_password_hash' WHERE metadata ? 'link_password' OR metadata ? 'link_password_hash'"
    )
  end

  def down, do: :ok
end

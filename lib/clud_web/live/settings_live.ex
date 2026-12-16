defmodule CludWeb.SettingsLive do
  use CludWeb, :live_view

  alias Clud.Accounts
  alias Clud.Accounts.User

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    {:ok,
     socket
     |> assign(:page_title, "Settings")
     |> assign(:active_tab, :settings)
     |> assign(:users, Accounts.list_users())
     |> assign(:password_status, nil)
     |> assign(:users_status, nil)
     |> assign(:password_form, to_form(Accounts.change_user_password(user)))
     |> assign(:new_user_form, to_form(User.registration_changeset(%User{}, %{})))}
  end

  @impl true
  def handle_event(
        "update_password",
        %{"current_password" => current_pw, "user" => user_params},
        socket
      ) do
    user = socket.assigns.current_user

    case Accounts.update_user_password(user, current_pw, user_params) do
      {:ok, updated_user} ->
        {:noreply,
         socket
         |> assign(:current_user, updated_user)
         |> assign(:password_form, to_form(Accounts.change_user_password(updated_user)))
         |> assign(:password_status, {:ok, "Password updated. Other sessions signed out."})}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:password_form, to_form(changeset))
         |> assign(:password_status, {:error, format_changeset_errors(changeset)})}
    end
  end

  def handle_event("create_user", %{"user" => params}, socket) do
    case Accounts.register_user(params) do
      {:ok, created} ->
        {:noreply,
         socket
         |> assign(:users, Accounts.list_users())
         |> assign(:new_user_form, to_form(User.registration_changeset(%User{}, %{})))
         |> assign(:users_status, {:ok, "Added #{created.email}"})}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:new_user_form, to_form(changeset))
         |> assign(:users_status, {:error, format_changeset_errors(changeset)})}
    end
  end

  def handle_event("delete_user", %{"id" => id}, socket) do
    user = Accounts.get_user!(id)

    case Accounts.delete_user(user) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:users, Accounts.list_users())
         |> assign(:users_status, {:ok, "Removed #{user.email}"})}

      {:error, :last_user} ->
        {:noreply, assign(socket, :users_status, {:error, "Cannot remove the last admin user."})}
    end
  end

  defp format_changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} ->
      "#{Phoenix.Naming.humanize(field)} #{Enum.join(errs, ", ")}"
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active_tab={@active_tab}>
      <div class="space-y-6 max-w-3xl">
        <div>
          <h1 class="text-2xl font-semibold text-white tracking-tight">Account &amp; Admin Users</h1>
          <p class="text-xs text-slate-400 mt-0.5">Manage passwords and admin accounts.</p>
        </div>

        <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-5 space-y-4">
          <h2 class="text-sm font-semibold text-white">Change Password</h2>
          <.form
            for={@password_form}
            id="change-password-form"
            phx-submit="update_password"
            class="space-y-3"
          >
            <input
              type="email"
              name="username"
              value={@current_user.email}
              autocomplete="username"
              tabindex="-1"
              aria-hidden="true"
              class="sr-only"
              readonly
            />
            <div>
              <label for="current_password" class="block text-xs text-slate-400 mb-1">
                Current password
              </label>
              <input
                id="current_password"
                type="password"
                name="current_password"
                autocomplete="current-password"
                required
                class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
              />
            </div>
            <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label for="new_password" class="block text-xs text-slate-400 mb-1">
                  New password (min 8 chars)
                </label>
                <input
                  id="new_password"
                  type="password"
                  name="user[password]"
                  autocomplete="new-password"
                  minlength="8"
                  required
                  class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
                />
              </div>
              <div>
                <label for="confirm_new_password" class="block text-xs text-slate-400 mb-1">
                  Confirm new password
                </label>
                <input
                  id="confirm_new_password"
                  type="password"
                  name="user[password_confirmation]"
                  autocomplete="new-password"
                  minlength="8"
                  required
                  class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
                />
              </div>
            </div>
            <div class="flex flex-wrap items-center gap-3">
              <button
                type="submit"
                class="px-4 py-2 rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 text-xs font-semibold cursor-pointer"
              >
                Update Password
              </button>
              <Layouts.inline_status status={@password_status} />
            </div>
          </.form>
        </div>

        <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-5 space-y-4">
          <div class="flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold text-white">Admin Users</h2>
            <Layouts.inline_status status={@users_status} />
          </div>
          <.form
            for={@new_user_form}
            id="create-user-form"
            phx-submit="create_user"
            class="grid grid-cols-1 sm:grid-cols-3 gap-3"
          >
            <input
              type="email"
              name="user[email]"
              placeholder="new-admin@example.com"
              required
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
            />
            <input
              type="password"
              name="user[password]"
              placeholder="Password (min 8 chars)"
              minlength="8"
              required
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
            />
            <button
              type="submit"
              class="rounded-lg bg-slate-800 hover:bg-slate-700 border border-slate-700 text-xs font-semibold text-white py-2 cursor-pointer"
            >
              Add Admin User
            </button>
          </.form>

          <ul class="divide-y divide-slate-800/80 text-xs">
            <li :for={u <- @users} class="py-2.5 flex items-center justify-between">
              <span class="font-mono text-slate-200">{u.email}</span>
              <button
                :if={u.id != @current_user.id}
                phx-click="delete_user"
                phx-value-id={u.id}
                data-confirm="Remove this user?"
                class="text-rose-400 hover:text-rose-300 cursor-pointer"
              >
                Remove
              </button>
              <span :if={u.id == @current_user.id} class="text-slate-500">Current user</span>
            </li>
          </ul>
        </div>
      </div>
    </Layouts.app>
    """
  end
end

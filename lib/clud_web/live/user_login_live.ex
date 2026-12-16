defmodule CludWeb.UserLoginLive do
  use CludWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")
    {:ok, assign(socket, form: form, page_title: "Sign In"), temporary_assigns: [form: form]}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-slate-950 flex items-center justify-center px-4">
      <div class="w-full max-w-sm bg-slate-900 border border-slate-800 rounded-2xl p-7 shadow-2xl">
        <div class="flex items-center gap-3 mb-6">
          <div class="w-10 h-10 rounded-xl bg-sky-500/15 border border-sky-500/40 flex items-center justify-center text-sky-400">
            <.icon name="hero-cloud-arrow-up" class="w-5 h-5" />
          </div>
          <div>
            <h1 class="text-xl font-semibold text-white tracking-tight">Clud</h1>
            <p class="text-xs text-slate-400">Sign in to manage files &amp; links</p>
          </div>
        </div>

        <div
          :if={Phoenix.Flash.get(@flash, :error)}
          class="mb-4 rounded-lg bg-rose-500/10 border border-rose-500/30 px-3 py-2 text-xs text-rose-300"
        >
          {Phoenix.Flash.get(@flash, :error)}
        </div>

        <div
          :if={Phoenix.Flash.get(@flash, :info)}
          class="mb-4 rounded-lg bg-emerald-500/10 border border-emerald-500/30 px-3 py-2 text-xs text-emerald-300"
        >
          {Phoenix.Flash.get(@flash, :info)}
        </div>

        <.form for={@form} id="login_form" action={~p"/login"} phx-update="ignore" class="space-y-4">
          <div>
            <label for="user_email" class="block text-xs font-medium text-slate-300 mb-1.5">
              Email
            </label>
            <input
              id="user_email"
              name="user[email]"
              type="email"
              value={@form[:email].value}
              required
              autocomplete="email"
              autofocus
              class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-sm text-white placeholder-slate-500 focus:outline-none focus:border-sky-500"
            />
          </div>

          <div>
            <label for="user_password" class="block text-xs font-medium text-slate-300 mb-1.5">
              Password
            </label>
            <input
              id="user_password"
              name="user[password]"
              type="password"
              required
              autocomplete="current-password"
              class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-sm text-white placeholder-slate-500 focus:outline-none focus:border-sky-500"
            />
          </div>

          <label class="flex items-center gap-2 text-xs text-slate-400 select-none cursor-pointer">
            <input
              type="checkbox"
              name="user[remember_me]"
              value="true"
              checked
              class="rounded border-slate-700 bg-slate-950 text-sky-500 focus:ring-sky-500"
            /> Keep me signed in for 30 days
          </label>

          <button
            type="submit"
            class="w-full rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 font-semibold py-2.5 text-sm transition cursor-pointer"
          >
            Sign in
          </button>
        </.form>
      </div>
    </div>
    """
  end
end

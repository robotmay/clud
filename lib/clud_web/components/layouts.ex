defmodule CludWeb.Layouts do
  @moduledoc """
  Layouts and shared navigation shell for Clud.
  """
  use CludWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, default: %{}
  attr :current_user, :any, default: nil
  attr :active_tab, :atom, default: :dashboard
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div class="min-h-screen flex flex-col bg-slate-950 text-slate-100">
      <header class="border-b border-slate-800/80 bg-slate-900/80 backdrop-blur sticky top-0 z-30">
        <div class="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 h-14 flex items-center justify-between gap-4">
          <div class="flex items-center gap-6">
            <.link
              navigate={~p"/admin"}
              class="flex items-center gap-2.5 text-white font-semibold tracking-tight"
            >
              <span class="w-7 h-7 rounded-lg bg-sky-500/15 border border-sky-500/40 flex items-center justify-center text-sky-400">
                <.icon name="hero-cloud-arrow-up" class="w-4 h-4" />
              </span>
              <span>Clud</span>
            </.link>

            <nav :if={@current_user} class="hidden md:flex items-center gap-1">
              <.nav_item navigate={~p"/admin"} active={@active_tab == :dashboard}>
                <.icon name="hero-chart-bar-square" class="w-4 h-4" /> Dashboard
              </.nav_item>
              <.nav_item navigate={~p"/admin/files"} active={@active_tab == :files}>
                <.icon name="hero-folder-open" class="w-4 h-4" /> Files
              </.nav_item>
              <.nav_item navigate={~p"/admin/domains"} active={@active_tab == :domains}>
                <.icon name="hero-globe-alt" class="w-4 h-4" /> Domains
              </.nav_item>
              <.nav_item navigate={~p"/admin/tokens"} active={@active_tab == :tokens}>
                <.icon name="hero-key" class="w-4 h-4" /> API & CLI
              </.nav_item>
              <.nav_item navigate={~p"/admin/settings"} active={@active_tab == :settings}>
                <.icon name="hero-cog-6-tooth" class="w-4 h-4" /> Settings
              </.nav_item>
              <a
                href={~p"/admin/beam"}
                class="px-3 py-1.5 rounded-lg text-xs font-medium text-slate-400 hover:text-slate-200 hover:bg-slate-800/70 transition flex items-center gap-1.5"
              >
                <.icon name="hero-cpu-chip" class="w-4 h-4" /> BEAM
              </a>
            </nav>
          </div>

          <div :if={@current_user} class="flex items-center gap-3">
            <span class="hidden sm:inline text-xs text-slate-400 font-mono">
              {@current_user.email}
            </span>
            <.link
              href={~p"/logout"}
              method="delete"
              class="px-2.5 py-1.5 rounded-lg text-xs font-medium text-slate-300 bg-slate-800 hover:bg-slate-700 border border-slate-700 transition"
            >
              Log out
            </.link>
          </div>
        </div>

        <nav
          :if={@current_user}
          class="md:hidden border-t border-slate-800/80 px-4 py-2 flex items-center gap-2 overflow-x-auto"
        >
          <.nav_item navigate={~p"/admin"} active={@active_tab == :dashboard}>Dashboard</.nav_item>
          <.nav_item navigate={~p"/admin/files"} active={@active_tab == :files}>Files</.nav_item>
          <.nav_item navigate={~p"/admin/domains"} active={@active_tab == :domains}>
            Domains
          </.nav_item>
          <.nav_item navigate={~p"/admin/tokens"} active={@active_tab == :tokens}>
            API & CLI
          </.nav_item>
          <.nav_item navigate={~p"/admin/settings"} active={@active_tab == :settings}>
            Settings
          </.nav_item>
        </nav>
      </header>

      <main class="flex-1 max-w-7xl w-full mx-auto px-4 sm:px-6 lg:px-8 py-6">
        {render_slot(@inner_block)}
      </main>
    </div>
    """
  end

  attr :status, :any, default: nil

  def inline_status(assigns) do
    ~H"""
    <%= case @status do %>
      <% {:ok, msg} -> %>
        <span class="inline-flex items-center gap-1 text-xs font-medium text-emerald-400">
          <.icon name="hero-check-circle-mini" class="w-4 h-4 shrink-0" />
          <span>{msg}</span>
        </span>
      <% {:error, msg} -> %>
        <span class="inline-flex items-center gap-1 text-xs font-medium text-rose-400">
          <.icon name="hero-exclamation-circle-mini" class="w-4 h-4 shrink-0" />
          <span>{msg}</span>
        </span>
      <% _ -> %>
    <% end %>
    """
  end

  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  slot :inner_block, required: true

  defp nav_item(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      class={[
        "px-3 py-1.5 rounded-lg text-xs font-medium transition flex items-center gap-1.5 whitespace-nowrap",
        if(@active,
          do: "bg-sky-500/15 text-sky-300 border border-sky-500/30",
          else: "text-slate-400 hover:text-slate-200 hover:bg-slate-800/70 border border-transparent"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end
end

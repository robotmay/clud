defmodule CludWeb.DashboardLive do
  use CludWeb, :live_view

  import CludWeb.FormatHelpers
  alias Clud.{Files, Stats, Storage}

  @tick_ms 15_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Files.subscribe()
      Process.send_after(self(), :tick, @tick_ms)
    end

    {:ok,
     socket
     |> assign(:page_title, "Dashboard")
     |> assign(:active_tab, :dashboard)
     |> refresh_state(false)}
  end

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick_ms)
    {:noreply, refresh_state(socket, false)}
  end

  def handle_info({_event, _payload}, socket) do
    {:noreply, refresh_state(socket, false)}
  end

  @impl true
  def handle_event("refresh_storage", _params, socket) do
    {:noreply, refresh_state(socket, true)}
  end

  defp refresh_state(socket, force_storage?) do
    summary = Stats.dashboard_summary()
    storage_health = Storage.health_check(force: force_storage?)
    storage_cfg = Storage.config()
    vm_memory_mb = div(:erlang.memory(:total), 1_048_576)

    socket
    |> assign(:summary, summary)
    |> assign(:storage_health, storage_health)
    |> assign(:storage_cfg, storage_cfg)
    |> assign(:vm_memory_mb, vm_memory_mb)
    |> assign(:node_count, 1 + length(Node.list()))
    |> assign(:last_updated, DateTime.utc_now())
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active_tab={@active_tab}>
      <div class="space-y-6">
        <div class="flex flex-wrap items-center justify-between gap-4">
          <div>
            <h1 class="text-2xl font-semibold text-white tracking-tight">Live Server Dashboard</h1>
            <p class="text-xs text-slate-400 mt-0.5">
              Real-time storage, SHA-256 verification, expiry &amp; download telemetry · {Calendar.strftime(
                @last_updated,
                "%H:%M:%S UTC"
              )}
            </p>
          </div>
          <div class="flex items-center gap-2">
            <.link
              navigate={~p"/admin/files"}
              class="px-3 py-1.5 rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 text-xs font-semibold transition"
            >
              Browse &amp; Upload Files
            </.link>
          </div>
        </div>

        <%!-- Storage Status Banner --%>
        <%= case @storage_health do %>
          <% :unconfigured -> %>
            <div class="rounded-xl border border-amber-500/40 bg-amber-500/10 p-4 flex flex-col sm:flex-row sm:items-center justify-between gap-3">
              <div class="flex items-start gap-3">
                <.icon
                  name="hero-exclamation-triangle"
                  class="w-5 h-5 text-amber-400 shrink-0 mt-0.5"
                />
                <div class="text-xs space-y-1">
                  <p class="font-semibold text-amber-200 text-sm">
                    S3 credentials not configured yet
                  </p>
                  <p class="text-amber-300/80">
                    Set <code class="font-mono bg-amber-950/60 px-1 rounded">S3_ENDPOINT</code>, <code class="font-mono bg-amber-950/60 px-1 rounded">S3_BUCKET</code>, <code class="font-mono bg-amber-950/60 px-1 rounded">S3_ACCESS_KEY_ID</code>, and
                    <code class="font-mono bg-amber-950/60 px-1 rounded">S3_SECRET_ACCESS_KEY</code>
                    in your environment to enable uploads.
                  </p>
                </div>
              </div>
              <button
                phx-click="refresh_storage"
                class="px-3 py-1.5 rounded-lg bg-amber-500/20 hover:bg-amber-500/30 border border-amber-500/40 text-amber-200 text-xs font-medium cursor-pointer shrink-0"
              >
                Re-check S3
              </button>
            </div>
          <% {:ok, info} -> %>
            <div class="rounded-xl border border-emerald-500/30 bg-emerald-500/5 px-4 py-3 flex flex-wrap items-center justify-between gap-3">
              <div class="flex items-center gap-2.5 text-xs">
                <span class="w-2 h-2 rounded-full bg-emerald-400 animate-pulse"></span>
                <span class="text-emerald-300 font-medium">S3 Healthy</span>
                <span class="text-slate-400 font-mono">
                  {info.bucket} @ {info.region} ({info.endpoint})
                </span>
              </div>
              <div class="flex items-center gap-4 text-xs text-slate-400 font-mono">
                <span>Cluster nodes: {@node_count}</span>
                <span>BEAM RAM: {@vm_memory_mb} MiB</span>
                <button
                  phx-click="refresh_storage"
                  class="text-sky-400 hover:text-sky-300 cursor-pointer"
                >
                  Check
                </button>
              </div>
            </div>
          <% {:error, reason} -> %>
            <div class="rounded-xl border border-rose-500/40 bg-rose-500/10 p-4 flex items-center justify-between gap-3">
              <div class="flex items-center gap-3 text-xs text-rose-200">
                <.icon name="hero-x-circle" class="w-5 h-5 text-rose-400 shrink-0" />
                <span>S3 storage check failed: <code class="font-mono">{inspect(reason)}</code></span>
              </div>
              <button
                phx-click="refresh_storage"
                class="px-3 py-1.5 rounded-lg bg-rose-500/20 hover:bg-rose-500/30 border border-rose-500/40 text-rose-200 text-xs font-medium cursor-pointer"
              >
                Retry
              </button>
            </div>
        <% end %>

        <%!-- KPI Cards --%>
        <div class="grid grid-cols-2 lg:grid-cols-4 gap-4">
          <.kpi_card
            label="Active Files"
            value={@summary.total_files}
            sub={"#{@summary.pending_uploads_count} pending/verifying"}
          />
          <.kpi_card
            label="Storage Used"
            value={format_bytes(@summary.total_bytes)}
            sub={"#{length(@summary.per_domain)} domains"}
          />
          <.kpi_card
            label="Downloads (24h)"
            value={@summary.downloads_24h}
            sub={"#{@summary.total_downloads} total"}
          />
          <.kpi_card
            label="Bandwidth Served"
            value={format_bytes(@summary.total_bytes_served)}
            sub={"#{format_bytes(@summary.bytes_served_24h)} in 24h"}
          />
        </div>

        <div class="grid grid-cols-1 lg:grid-cols-3 gap-6">
          <%!-- Domain Breakdown --%>
          <div class="lg:col-span-2 rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
            <div class="px-4 py-3 border-b border-slate-800 flex items-center justify-between">
              <h2 class="text-sm font-semibold text-white">Domains &amp; Root Namespaces</h2>
              <.link navigate={~p"/admin/domains"} class="text-xs text-sky-400 hover:text-sky-300">
                Manage &rarr;
              </.link>
            </div>
            <div class="overflow-x-auto">
              <table class="w-full text-left text-xs">
                <thead class="bg-slate-950/60 text-slate-400 uppercase tracking-wider text-[11px]">
                  <tr>
                    <th class="px-4 py-2.5">Domain</th>
                    <th class="px-4 py-2.5 text-right">Files</th>
                    <th class="px-4 py-2.5 text-right">Stored</th>
                    <th class="px-4 py-2.5 text-right">Downloads</th>
                    <th class="px-4 py-2.5 text-right">Served</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-800/80">
                  <tr :for={d <- @summary.per_domain} class="hover:bg-slate-800/30">
                    <td class="px-4 py-2.5">
                      <.link
                        navigate={~p"/admin/files/#{d.id}"}
                        class="font-mono text-sky-300 hover:underline"
                      >
                        {d.host}
                      </.link>
                      <span
                        :if={d.is_primary}
                        class="ml-1.5 px-1.5 py-0.5 rounded bg-sky-500/15 text-sky-300 text-[10px]"
                      >
                        primary
                      </span>
                    </td>
                    <td class="px-4 py-2.5 text-right font-mono text-slate-200">{d.file_count}</td>
                    <td class="px-4 py-2.5 text-right font-mono text-slate-200">
                      {format_bytes(d.storage_bytes)}
                    </td>
                    <td class="px-4 py-2.5 text-right font-mono text-slate-200">{d.downloads}</td>
                    <td class="px-4 py-2.5 text-right font-mono text-slate-400">
                      {format_bytes(d.bytes_served)}
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>

          <%!-- Expiring Soon + Links --%>
          <div class="rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
            <div class="px-4 py-3 border-b border-slate-800 flex items-center justify-between">
              <h2 class="text-sm font-semibold text-white">Expiring Within 24h</h2>
              <span class="text-xs font-mono text-amber-400">{@summary.expiring_soon_count}</span>
            </div>
            <div class="p-4">
              <p :if={@summary.expiring_soon_files == []} class="text-xs text-slate-500">
                No files expiring in the next 24 hours.
              </p>
              <ul :if={@summary.expiring_soon_files != []} class="space-y-2.5">
                <li
                  :for={f <- @summary.expiring_soon_files}
                  class="flex items-center justify-between gap-2 text-xs"
                >
                  <div class="min-w-0">
                    <p class="font-mono text-slate-200 truncate">{f.path}</p>
                    <p class="text-[11px] text-slate-500">
                      {f.domain_host} · {format_bytes(f.size_bytes)}
                    </p>
                  </div>
                  <span class="px-2 py-0.5 rounded bg-amber-500/15 text-amber-300 font-mono text-[11px] shrink-0">
                    {format_expiry(f.expires_at)}
                  </span>
                </li>
              </ul>
              <div class="mt-4 pt-3 border-t border-slate-800 flex items-center justify-between text-xs text-slate-400">
                <span>Active Share Links</span>
                <span class="font-mono text-white font-semibold">{@summary.active_links}</span>
              </div>
            </div>
          </div>
        </div>

        <%!-- Live Activity Feed --%>
        <div class="rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
          <div class="px-4 py-3 border-b border-slate-800 flex items-center justify-between">
            <h2 class="text-sm font-semibold text-white">Live Activity Feed</h2>
            <span class="text-[11px] text-slate-500 font-mono">PubSub real-time stream</span>
          </div>
          <div :if={@summary.recent_activity == []} class="p-6 text-center text-xs text-slate-500">
            No upload or download activity recorded yet.
          </div>
          <ul :if={@summary.recent_activity != []} class="divide-y divide-slate-800/80">
            <li
              :for={item <- @summary.recent_activity}
              class="px-4 py-2.5 flex items-center justify-between gap-4 text-xs"
            >
              <div class="flex items-center gap-3 min-w-0">
                <%= if item.type == "upload" do %>
                  <span class="px-2 py-0.5 rounded bg-sky-500/15 text-sky-300 font-mono text-[10px] uppercase shrink-0">
                    upload
                  </span>
                <% else %>
                  <span class="px-2 py-0.5 rounded bg-emerald-500/15 text-emerald-300 font-mono text-[10px] uppercase shrink-0">
                    download
                  </span>
                <% end %>
                <span class="font-mono text-slate-200 truncate">{item.domain_host}/{item.path}</span>
                <span
                  :if={item.type == "upload" && item.sha256_verified}
                  class="text-emerald-400 text-[11px]"
                  title="SHA-256 Verified"
                >
                  ✓ sha256
                </span>
                <span
                  :if={item.type == "download"}
                  class="text-slate-500 font-mono text-[11px] hidden sm:inline"
                >
                  {item.access_type} {if item.client_ip, do: "· #{item.client_ip}"}
                </span>
              </div>
              <div class="flex items-center gap-3 shrink-0 font-mono text-slate-400">
                <span>{format_bytes(item.size_bytes)}</span>
                <span class="text-slate-500">{format_relative(item.at)}</span>
              </div>
            </li>
          </ul>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :sub, :string, default: ""

  defp kpi_card(assigns) do
    ~H"""
    <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-4">
      <p class="text-[11px] uppercase tracking-wider text-slate-400 font-medium">{@label}</p>
      <p class="text-2xl font-semibold text-white font-mono mt-1">{@value}</p>
      <p class="text-xs text-slate-500 mt-1">{@sub}</p>
    </div>
    """
  end
end

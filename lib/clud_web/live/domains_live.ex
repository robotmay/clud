defmodule CludWeb.DomainsLive do
  use CludWeb, :live_view

  import CludWeb.FormatHelpers
  alias Clud.{Domains, Files.PathUtil}
  alias Clud.Domains.Domain

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Domains")
     |> assign(:active_tab, :domains)
     |> assign(:domains, Domains.list_domains())
     |> assign(:domain_status, nil)
     |> assign(:form, to_form(Domains.change_domain(%Domain{})))}
  end

  @impl true
  def handle_event("create_domain", %{"domain" => params}, socket) do
    params = normalize_ttl_param(params)

    case Domains.create_domain(params) do
      {:ok, domain} ->
        {:noreply,
         socket
         |> assign(:domains, Domains.list_domains())
         |> assign(:form, to_form(Domains.change_domain(%Domain{})))
         |> assign(:domain_status, {:ok, "Added #{domain.host}"})}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:form, to_form(changeset))
         |> assign(:domain_status, {:error, format_errors(changeset)})}
    end
  end

  def handle_event("toggle_enabled", %{"id" => id}, socket) do
    domain = Domains.get_domain!(id)
    {:ok, _} = Domains.update_domain(domain, %{enabled: not domain.enabled})
    {:noreply, assign(socket, :domains, Domains.list_domains())}
  end

  def handle_event("toggle_default_public", %{"id" => id}, socket) do
    domain = Domains.get_domain!(id)
    {:ok, _} = Domains.update_domain(domain, %{default_public: not domain.default_public})
    {:noreply, assign(socket, :domains, Domains.list_domains())}
  end

  def handle_event("delete_domain", %{"id" => id}, socket) do
    domain = Domains.get_domain!(id)

    case Domains.delete_domain(domain) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:domains, Domains.list_domains())
         |> assign(:domain_status, {:ok, "Removed #{domain.host}"})}

      {:error, _} ->
        {:noreply,
         assign(socket, :domain_status, {:error, "Cannot delete primary or last domain."})}
    end
  end

  defp format_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {field, errs} -> "#{field}: #{Enum.join(errs, ", ")}" end)
  end

  defp normalize_ttl_param(params) do
    case PathUtil.parse_ttl(params["default_ttl_input"]) do
      {:ok, secs} -> Map.put(params, "default_ttl_seconds", secs)
      _ -> params
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active_tab={@active_tab}>
      <div class="space-y-6">
        <div>
          <h1 class="text-2xl font-semibold text-white tracking-tight">Domain Namespaces</h1>
          <p class="text-xs text-slate-400 mt-0.5">
            Each domain maps to its own top-level parent folder in S3 (<code class="font-mono">root_prefix/</code>) and isolated folder tree.
          </p>
        </div>

        <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-5 space-y-3">
          <div class="flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold text-white">Add Domain</h2>
            <Layouts.inline_status status={@domain_status} />
          </div>
          <.form for={@form} phx-submit="create_domain" class="grid grid-cols-1 sm:grid-cols-5 gap-3">
            <div>
              <input
                type="text"
                name="domain[host]"
                value={@form[:host].value}
                placeholder="assets.example.com"
                required
                class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white font-mono"
              />
            </div>
            <div>
              <input
                type="text"
                name="domain[root_prefix]"
                value={@form[:root_prefix].value}
                placeholder="S3 parent folder (auto)"
                class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white font-mono"
              />
            </div>
            <div>
              <input
                type="text"
                name="domain[label]"
                value={@form[:label].value}
                placeholder="Display label (optional)"
                class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
              />
            </div>
            <div>
              <input
                type="text"
                name="domain[default_ttl_input]"
                placeholder="Default TTL (e.g. 7d)"
                class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
              />
            </div>
            <button
              type="submit"
              class="rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 font-semibold py-2 text-xs cursor-pointer"
            >
              Add Domain
            </button>
          </.form>
        </div>

        <div class="rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
          <table class="w-full text-left text-xs">
            <thead class="bg-slate-950/60 text-slate-400 uppercase tracking-wider text-[11px]">
              <tr>
                <th class="px-4 py-2.5">Host</th>
                <th class="px-4 py-2.5">S3 Parent Prefix</th>
                <th class="px-4 py-2.5">Default TTL</th>
                <th class="px-4 py-2.5">Default Public</th>
                <th class="px-4 py-2.5">Status</th>
                <th class="px-4 py-2.5 text-right">Actions</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-800/80">
              <tr :for={d <- @domains} class="hover:bg-slate-800/30">
                <td class="px-4 py-3 font-mono text-white">
                  {d.host}
                  <span
                    :if={d.is_primary}
                    class="ml-1.5 px-1.5 py-0.5 rounded bg-sky-500/15 text-sky-300 text-[10px]"
                  >
                    primary
                  </span>
                </td>
                <td class="px-4 py-3 font-mono text-slate-300">{d.root_prefix}/</td>
                <td class="px-4 py-3 font-mono text-slate-300">
                  {format_ttl_seconds(d.default_ttl_seconds)}
                </td>
                <td class="px-4 py-3">
                  <button
                    phx-click="toggle_default_public"
                    phx-value-id={d.id}
                    class={[
                      "px-2 py-0.5 rounded text-[11px] cursor-pointer",
                      if(d.default_public,
                        do: "bg-emerald-500/15 text-emerald-300",
                        else: "bg-slate-800 text-slate-400"
                      )
                    ]}
                  >
                    {if d.default_public, do: "Public", else: "Private"}
                  </button>
                </td>
                <td class="px-4 py-3">
                  <button
                    phx-click="toggle_enabled"
                    phx-value-id={d.id}
                    class={[
                      "px-2 py-0.5 rounded text-[11px] cursor-pointer",
                      if(d.enabled,
                        do: "bg-emerald-500/15 text-emerald-300",
                        else: "bg-rose-500/15 text-rose-300"
                      )
                    ]}
                  >
                    {if d.enabled, do: "Enabled", else: "Disabled"}
                  </button>
                </td>
                <td class="px-4 py-3 text-right">
                  <button
                    :if={not d.is_primary}
                    phx-click="delete_domain"
                    phx-value-id={d.id}
                    data-confirm="Delete this domain and all of its files?"
                    class="text-rose-400 hover:text-rose-300 cursor-pointer"
                  >
                    Delete
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div class="rounded-xl border border-slate-800 bg-slate-900/40 p-4 text-xs text-slate-400 space-y-1">
          <p class="font-semibold text-slate-200">Adding a new domain</p>
          <p>
            Point the domain's DNS <code class="font-mono text-slate-300">A</code>
            or <code class="font-mono text-slate-300">CNAME</code>
            record at your server and configure your reverse proxy to forward the hostname to Clud with TLS.
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end

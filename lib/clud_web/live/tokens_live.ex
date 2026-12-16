defmodule CludWeb.TokensLive do
  use CludWeb, :live_view

  import CludWeb.FormatHelpers
  alias Clud.{Accounts, Domains, Files.PathUtil}

  @impl true
  def mount(_params, _session, socket) do
    domains = Domains.list_domains()
    primary = Enum.find(domains, & &1.is_primary) || List.first(domains)

    {:ok,
     socket
     |> assign(:page_title, "API & CLI")
     |> assign(:active_tab, :tokens)
     |> assign(:domains, domains)
     |> assign(:primary_host, if(primary, do: primary.host, else: "files.example.com"))
     |> assign(:tokens, Accounts.list_api_tokens())
     |> assign(:token_status, nil)
     |> assign(:new_secret, nil)}
  end

  @impl true
  def handle_event("create_token", params, socket) do
    expires_at =
      case PathUtil.parse_ttl(params["expires_in"]) do
        {:ok, nil} ->
          nil

        {:ok, secs} ->
          DateTime.utc_now() |> DateTime.add(secs, :second) |> DateTime.truncate(:second)

        _ ->
          nil
      end

    domain_id = if params["domain_id"] == "", do: nil, else: params["domain_id"]

    case Accounts.create_api_token(socket.assigns.current_user, %{
           name: params["name"],
           domain_id: domain_id,
           folder_prefix: params["folder_prefix"],
           expires_at: expires_at
         }) do
      {:ok, token, secret} ->
        {:noreply,
         socket
         |> assign(:new_secret, secret)
         |> assign(:tokens, Accounts.list_api_tokens())
         |> assign(:token_status, {:ok, "Created #{token.name}"})}

      {:error, _} ->
        {:noreply, assign(socket, :token_status, {:error, "Failed to create API token."})}
    end
  end

  def handle_event("revoke_token", %{"id" => id}, socket) do
    token = Accounts.get_api_token!(id)
    {:ok, _} = Accounts.revoke_api_token(token)

    {:noreply,
     socket
     |> assign(:tokens, Accounts.list_api_tokens())
     |> assign(:token_status, {:ok, "Revoked #{token.name}"})}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active_tab={@active_tab}>
      <div class="space-y-6">
        <div>
          <h1 class="text-2xl font-semibold text-white tracking-tight">
            API Tokens &amp; CLI Uploads
          </h1>
          <p class="text-xs text-slate-400 mt-0.5">
            Create Bearer tokens for LLMs, CI pipelines, and command-line artifact uploads.
          </p>
        </div>

        <div
          :if={@new_secret}
          class="rounded-xl border border-emerald-500/40 bg-emerald-500/10 p-4 space-y-3"
        >
          <p class="text-xs font-semibold text-emerald-300">
            New API Token (shown once — save it now):
          </p>
          <div class="flex items-center gap-2">
            <code class="flex-1 rounded-lg bg-slate-950 border border-emerald-500/30 px-3 py-2 text-xs font-mono text-emerald-200 select-all">
              {@new_secret}
            </code>
            <button
              id="copy-new-secret"
              phx-hook="CopyToClipboard"
              data-copy-text={@new_secret}
              class="px-3 py-2 rounded-lg bg-emerald-500 hover:bg-emerald-400 text-slate-950 text-xs font-semibold cursor-pointer"
            >
              Copy Token
            </button>
          </div>
          <div class="space-y-1">
            <p class="text-[11px] text-emerald-300/80">
              One-time CLI login (saves to <code class="font-mono">~/.config/clud/config.json</code>):
            </p>
            <div class="flex items-center gap-2">
              <code class="flex-1 rounded-lg bg-slate-950 border border-emerald-500/30 px-3 py-2 text-xs font-mono text-sky-300 select-all overflow-x-auto">
                clud-upload auth {@new_secret} --url https://{@primary_host}
              </code>
              <button
                id="copy-auth-cmd"
                phx-hook="CopyToClipboard"
                data-copy-text={"clud-upload auth #{@new_secret} --url https://#{@primary_host}"}
                class="px-3 py-2 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-100 text-xs font-medium cursor-pointer shrink-0"
              >
                Copy Setup
              </button>
            </div>
          </div>
        </div>

        <%!-- Create Token Form --%>
        <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-5 space-y-3">
          <div class="flex items-center justify-between gap-3">
            <h2 class="text-sm font-semibold text-white">Create API Token</h2>
            <Layouts.inline_status status={@token_status} />
          </div>
          <form phx-submit="create_token" class="grid grid-cols-1 sm:grid-cols-5 gap-3">
            <input
              type="text"
              name="name"
              placeholder="Token name (e.g. claude-artifacts)"
              required
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
            />
            <select
              name="domain_id"
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-slate-200"
            >
              <option value="">All domains</option>
              <option :for={d <- @domains} value={d.id}>{d.host}</option>
            </select>
            <input
              type="text"
              name="folder_prefix"
              placeholder="Folder prefix (opt, e.g. llm)"
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white font-mono"
            />
            <input
              type="text"
              name="expires_in"
              placeholder="TTL (e.g. 90d, never)"
              class="rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
            />
            <button
              type="submit"
              class="rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 font-semibold py-2 text-xs cursor-pointer"
            >
              Create Token
            </button>
          </form>
        </div>

        <%!-- Token List --%>
        <div class="rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
          <table class="w-full text-left text-xs">
            <thead class="bg-slate-950/60 text-slate-400 uppercase tracking-wider text-[11px]">
              <tr>
                <th class="px-4 py-2.5">Name</th>
                <th class="px-4 py-2.5">Prefix</th>
                <th class="px-4 py-2.5">Scope</th>
                <th class="px-4 py-2.5">Last Used</th>
                <th class="px-4 py-2.5">Expires</th>
                <th class="px-4 py-2.5 text-right">Actions</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-800/80">
              <tr :for={t <- @tokens} class={["hover:bg-slate-800/30", t.revoked_at && "opacity-50"]}>
                <td class="px-4 py-2.5 font-medium text-white">{t.name}</td>
                <td class="px-4 py-2.5 font-mono text-slate-400">{t.token_prefix}...</td>
                <td class="px-4 py-2.5 font-mono text-slate-300">
                  {if t.domain, do: t.domain.host, else: "*"}
                  {if t.folder_prefix, do: "/#{t.folder_prefix}/", else: "/"}
                </td>
                <td class="px-4 py-2.5 font-mono text-slate-400">
                  {format_relative(t.last_used_at)}
                </td>
                <td class="px-4 py-2.5 font-mono text-slate-400">
                  {if t.revoked_at, do: "Revoked", else: format_expiry(t.expires_at)}
                </td>
                <td class="px-4 py-2.5 text-right">
                  <button
                    :if={is_nil(t.revoked_at)}
                    phx-click="revoke_token"
                    phx-value-id={t.id}
                    data-confirm="Revoke this API token immediately?"
                    class="text-rose-400 hover:text-rose-300 cursor-pointer"
                  >
                    Revoke
                  </button>
                </td>
              </tr>
              <tr :if={@tokens == []}>
                <td colspan="6" class="px-4 py-6 text-center text-slate-500">
                  No API tokens created yet.
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <%!-- CLI & LLM Quick Reference --%>
        <div class="rounded-xl border border-slate-800 bg-slate-900/60 p-5 space-y-4 text-xs">
          <h2 class="text-sm font-semibold text-white">CLI &amp; LLM Upload Reference</h2>

          <div class="space-y-1.5">
            <p class="text-slate-400">
              1. Install the zero-dependency Python 3 CLI and save credentials once (<code class="font-mono">~/.config/clud/config.json</code>):
            </p>
            <pre class="rounded-lg bg-slate-950 border border-slate-800 p-3 font-mono text-sky-300 overflow-x-auto">curl -fsSL https://{@primary_host}/cli/clud-upload -o ~/.local/bin/clud-upload &amp;&amp; chmod +x ~/.local/bin/clud-upload
    clud-upload auth clud_... --url https://{@primary_host}</pre>
          </div>

          <div class="space-y-1.5">
            <p class="text-slate-400">2. Upload any file directly (no env vars needed):</p>
            <pre class="rounded-lg bg-slate-950 border border-slate-800 p-3 font-mono text-emerald-300 overflow-x-auto">clud-upload ./report.pdf llm/2026/report.pdf --expires 7d</pre>
          </div>

          <div class="space-y-1.5">
            <p class="text-slate-400">
              3. Or upload directly with <code class="font-mono">curl</code>
              (streaming SHA-256 verified):
            </p>
            <pre class="rounded-lg bg-slate-950 border border-slate-800 p-3 font-mono text-slate-300 overflow-x-auto">SHA=$(sha256sum ./artifact.tar.gz | awk '&#123;print $1&#125;')
    curl -fsSL -X PUT "https://{@primary_host}/api/v1/files/llm/builds/artifact.tar.gz" \
    -H "Authorization: Bearer clud_..." \
    -H "X-Content-SHA256: $SHA" \
    -H "X-Clud-Expires-In: 7d" \
    --upload-file ./artifact.tar.gz</pre>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end
end

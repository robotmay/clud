defmodule CludWeb.FilesLive do
  use CludWeb, :live_view

  import CludWeb.FormatHelpers
  alias Clud.{Domains, Files, Storage}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Files.subscribe()
    end

    domains = Domains.list_enabled_domains()

    {:ok,
     socket
     |> assign(:page_title, "Files")
     |> assign(:active_tab, :files)
     |> assign(:domains, domains)
     |> assign(:selected_file, nil)
     |> assign(:editing_expiry_file, nil)
     |> assign(:new_folder_name, "")
     |> assign(:folder_status, nil)
     |> assign(:link_status, nil)
     |> assign(:expiry_status, nil)
     |> assign(:storage_configured, Storage.configured?())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    domains = Domains.list_enabled_domains()

    domain =
      case params["domain_id"] do
        nil -> Enum.find(domains, & &1.is_primary) || List.first(domains)
        id -> Enum.find(domains, &(&1.id == id)) || List.first(domains)
      end

    folder_path =
      case params["path"] do
        list when is_list(list) and list != [] -> Enum.join(list, "/")
        _ -> nil
      end

    {:noreply,
     socket
     |> assign(:domains, domains)
     |> assign(:current_domain, domain)
     |> assign(:folder_path, folder_path)
     |> assign(:folder_status, nil)
     |> load_contents()}
  end

  @impl true
  def handle_info({_event, _payload}, socket) do
    {:noreply, load_contents(socket)}
  end

  @impl true
  def handle_event("upload_completed", _params, socket) do
    {:noreply,
     socket
     |> assign(:folder_status, {:ok, "File uploaded and verified."})
     |> load_contents()}
  end

  def handle_event("create_folder", %{"name" => raw_name}, socket) do
    domain = socket.assigns.current_domain
    clean_name = raw_name |> String.trim() |> String.trim("/")

    target_path =
      case socket.assigns.folder_path do
        nil -> clean_name
        prefix -> "#{prefix}/#{clean_name}"
      end

    case Files.create_folder(domain, target_path) do
      {:ok, folder} ->
        {:noreply,
         socket
         |> assign(:new_folder_name, "")
         |> assign(:folder_status, {:ok, "Created #{folder.name}/"})
         |> load_contents()}

      {:error, _} ->
        {:noreply, assign(socket, :folder_status, {:error, "Invalid folder name."})}
    end
  end

  def handle_event("toggle_folder_public", %{"id" => folder_id}, socket) do
    folder = Enum.find(socket.assigns.folders, &(&1.id == folder_id))

    if folder do
      {:ok, _} = Files.toggle_folder_public(folder)
    end

    {:noreply, load_contents(socket)}
  end

  def handle_event("delete_folder", %{"id" => folder_id}, socket) do
    folder = Enum.find(socket.assigns.folders, &(&1.id == folder_id))

    if folder do
      {:ok, _} = Files.delete_folder(socket.assigns.current_domain, folder)
    end

    {:noreply,
     socket
     |> assign(:folder_status, {:ok, "Folder deleted."})
     |> load_contents()}
  end

  def handle_event("toggle_file_public", %{"id" => file_id}, socket) do
    file = Files.get_file!(file_id)
    {:ok, _} = Files.toggle_file_public(file)
    {:noreply, load_contents(socket)}
  end

  def handle_event("delete_file", %{"id" => file_id}, socket) do
    file = Files.get_file!(file_id)
    :ok = Files.delete_file(file)

    socket =
      if socket.assigns.selected_file && socket.assigns.selected_file.id == file_id do
        assign(socket, :selected_file, nil)
      else
        socket
      end

    {:noreply,
     socket
     |> assign(:folder_status, {:ok, "Deleted #{file.filename}"})
     |> load_contents()}
  end

  def handle_event("open_links", %{"id" => file_id}, socket) do
    file = Files.get_file!(file_id)
    {:noreply, socket |> assign(:selected_file, file) |> assign(:link_status, nil)}
  end

  def handle_event("close_links", _params, socket) do
    {:noreply, socket |> assign(:selected_file, nil) |> assign(:link_status, nil)}
  end

  def handle_event("create_share_link", params, socket) do
    file = Files.get_file!(params["file_id"])

    case Files.create_share_link(file, %{
           created_by_id: socket.assigns.current_user.id,
           label: params["label"],
           expires_in: params["expires_in"],
           max_downloads: params["max_downloads"],
           password: params["password"]
         }) do
      {:ok, _link} ->
        updated = Files.get_file!(file.id)

        {:noreply,
         socket
         |> assign(:selected_file, updated)
         |> assign(:link_status, {:ok, "Link created."})
         |> load_contents()}

      {:error, _} ->
        {:noreply, assign(socket, :link_status, {:error, "Could not create share link."})}
    end
  end

  def handle_event("revoke_share_link", %{"id" => link_id}, socket) do
    link = Files.get_share_link(link_id)

    if link do
      {:ok, _} = Files.revoke_share_link(link)
    end

    updated =
      if socket.assigns.selected_file,
        do: Files.get_file!(socket.assigns.selected_file.id),
        else: nil

    {:noreply,
     socket
     |> assign(:selected_file, updated)
     |> assign(:link_status, {:ok, "Link revoked."})
     |> load_contents()}
  end

  def handle_event("open_expiry", %{"id" => file_id}, socket) do
    file = Files.get_file!(file_id)
    {:noreply, socket |> assign(:editing_expiry_file, file) |> assign(:expiry_status, nil)}
  end

  def handle_event("close_expiry", _params, socket) do
    {:noreply, socket |> assign(:editing_expiry_file, nil) |> assign(:expiry_status, nil)}
  end

  def handle_event("save_expiry", %{"file_id" => file_id, "ttl" => ttl}, socket) do
    file = Files.get_file!(file_id)

    case Files.update_file_expiry(file, ttl) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:editing_expiry_file, nil)
         |> assign(:expiry_status, nil)
         |> assign(:folder_status, {:ok, "Expiry updated for #{file.filename}"})
         |> load_contents()}

      {:error, _} ->
        {:noreply,
         assign(socket, :expiry_status, {:error, "Invalid duration (e.g. 24h, 7d, never)."})}
    end
  end

  def handle_event("admin_download", %{"id" => file_id}, socket) do
    file = Files.get_file!(file_id)
    url = Files.admin_download_url(file)
    {:noreply, redirect(socket, external: url)}
  end

  defp load_contents(socket) do
    case socket.assigns[:current_domain] do
      nil ->
        assign(socket, folders: [], files: [])

      domain ->
        case Files.list_folder_contents(domain, socket.assigns[:folder_path]) do
          {:ok, %{folders: folders, files: files}} ->
            assign(socket, folders: folders, files: files)

          {:error, :folder_not_found} ->
            socket
            |> assign(:folder_status, {:error, "Folder not found."})
            |> assign(folders: [], files: [])
        end
    end
  end

  defp breadcrumbs(nil), do: []

  defp breadcrumbs(folder_path) do
    folder_path
    |> String.split("/", trim: true)
    |> Enum.scan([], fn seg, acc -> acc ++ [seg] end)
    |> Enum.map(fn segs -> %{name: List.last(segs), path: Enum.join(segs, "/")} end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active_tab={@active_tab}>
      <div class="space-y-5">
        <%!-- Domain Tabs --%>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div class="flex items-center gap-2 overflow-x-auto">
            <.link
              :for={d <- @domains}
              navigate={~p"/admin/files/#{d.id}"}
              class={[
                "px-3 py-1.5 rounded-lg text-xs font-mono border transition whitespace-nowrap",
                if(@current_domain && @current_domain.id == d.id,
                  do: "bg-sky-500/15 border-sky-500/40 text-sky-300",
                  else: "bg-slate-900 border-slate-800 text-slate-400 hover:text-slate-200"
                )
              ]}
            >
              {d.host}
            </.link>
          </div>

          <div class="flex items-center gap-3">
            <Layouts.inline_status status={@folder_status} />
            <form phx-submit="create_folder" class="flex items-center gap-2">
              <input
                type="text"
                name="name"
                value={@new_folder_name}
                placeholder="New folder..."
                required
                class="rounded-lg bg-slate-900 border border-slate-700 px-2.5 py-1.5 text-xs text-white placeholder-slate-500 focus:outline-none focus:border-sky-500"
              />
              <button
                type="submit"
                class="px-3 py-1.5 rounded-lg bg-slate-800 hover:bg-slate-700 border border-slate-700 text-xs font-medium text-slate-200 cursor-pointer"
              >
                + Folder
              </button>
            </form>
          </div>
        </div>

        <%!-- Breadcrumbs --%>
        <div
          :if={@current_domain}
          class="flex items-center gap-1.5 text-xs font-mono text-slate-400 flex-wrap"
        >
          <.link
            navigate={~p"/admin/files/#{@current_domain.id}"}
            class="text-sky-400 hover:underline"
          >
            {@current_domain.host}/
          </.link>
          <span :for={crumb <- breadcrumbs(@folder_path)} class="flex items-center gap-1.5">
            <.link
              navigate={"/admin/files/#{@current_domain.id}/#{crumb.path}"}
              class="text-sky-400 hover:underline"
            >
              {crumb.name}/
            </.link>
          </span>
        </div>

        <%!-- Upload Dropzone --%>
        <div
          :if={@current_domain && @storage_configured}
          id="s3-uploader"
          phx-hook="S3Uploader"
          data-domain-host={@current_domain.host}
          data-folder-path={@folder_path || ""}
          class="rounded-xl border border-dashed border-slate-700 bg-slate-900/40 p-4 space-y-3"
        >
          <div
            data-dropzone
            class="flex flex-col sm:flex-row sm:items-center justify-between gap-4 rounded-lg p-3 border border-transparent transition"
          >
            <div class="flex items-center gap-3">
              <div class="w-9 h-9 rounded-lg bg-sky-500/15 border border-sky-500/30 flex items-center justify-center text-sky-400 shrink-0">
                <.icon name="hero-arrow-up-tray" class="w-5 h-5" />
              </div>
              <div>
                <p class="text-sm font-medium text-white">Drop files here or choose to upload</p>
                <p class="text-xs text-slate-400">
                  Direct-to-S3 multipart upload (up to 5 TiB) with streaming SHA-256 verification
                </p>
              </div>
            </div>

            <div class="flex flex-wrap items-center gap-3">
              <select
                name="expires_in"
                class="rounded-lg bg-slate-950 border border-slate-700 px-2.5 py-1.5 text-xs text-slate-200"
              >
                <option value="">Default expiry</option>
                <option value="1h">1 hour</option>
                <option value="24h">24 hours</option>
                <option value="7d">7 days</option>
                <option value="30d">30 days</option>
                <option value="never">Never</option>
              </select>

              <label class="flex items-center gap-1.5 text-xs text-slate-300 cursor-pointer">
                <input
                  type="checkbox"
                  name="is_public"
                  class="rounded border-slate-700 bg-slate-950 text-sky-500"
                /> Public path
              </label>

              <label class="px-3 py-1.5 rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 text-xs font-semibold cursor-pointer transition">
                Select Files <input type="file" multiple class="hidden" />
              </label>
            </div>
          </div>

          <div data-upload-queue class="space-y-2"></div>
        </div>

        <div
          :if={not @storage_configured}
          class="rounded-xl border border-amber-500/40 bg-amber-500/10 p-4 text-xs text-amber-200"
        >
          Configure <code class="font-mono bg-amber-950/60 px-1 rounded">S3_ENDPOINT</code>, <code class="font-mono bg-amber-950/60 px-1 rounded">S3_BUCKET</code>, <code class="font-mono bg-amber-950/60 px-1 rounded">S3_ACCESS_KEY_ID</code>, and
          <code class="font-mono bg-amber-950/60 px-1 rounded">S3_SECRET_ACCESS_KEY</code>
          in your environment to enable file uploads.
        </div>

        <%!-- Folder & File Table --%>
        <div class="rounded-xl border border-slate-800 bg-slate-900/60 overflow-hidden">
          <div class="overflow-x-auto">
            <table class="w-full text-left text-xs">
              <thead class="bg-slate-950/60 text-slate-400 uppercase tracking-wider text-[11px]">
                <tr>
                  <th class="px-4 py-2.5">Name</th>
                  <th class="px-4 py-2.5 text-right">Size</th>
                  <th class="px-4 py-2.5">Integrity</th>
                  <th class="px-4 py-2.5">Visibility</th>
                  <th class="px-4 py-2.5">Expires</th>
                  <th class="px-4 py-2.5 text-right">Downloads</th>
                  <th class="px-4 py-2.5 text-right">Actions</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-800/80">
                <tr :for={folder <- @folders} class="hover:bg-slate-800/30">
                  <td class="px-4 py-2.5">
                    <.link
                      navigate={"/admin/files/#{@current_domain.id}/#{folder.path}"}
                      class="flex items-center gap-2 font-mono text-amber-300 hover:underline"
                    >
                      <.icon name="hero-folder" class="w-4 h-4 text-amber-400 shrink-0" />
                      {folder.name}/
                    </.link>
                  </td>
                  <td class="px-4 py-2.5 text-right text-slate-500">—</td>
                  <td class="px-4 py-2.5 text-slate-500">—</td>
                  <td class="px-4 py-2.5">
                    <button
                      phx-click="toggle_folder_public"
                      phx-value-id={folder.id}
                      class={[
                        "px-2 py-0.5 rounded text-[11px] font-medium cursor-pointer",
                        if(folder.is_public,
                          do: "bg-emerald-500/15 text-emerald-300",
                          else: "bg-slate-800 text-slate-400"
                        )
                      ]}
                    >
                      {if folder.is_public, do: "Public", else: "Private"}
                    </button>
                  </td>
                  <td class="px-4 py-2.5 text-slate-500">—</td>
                  <td class="px-4 py-2.5 text-right text-slate-500">—</td>
                  <td class="px-4 py-2.5 text-right">
                    <button
                      phx-click="delete_folder"
                      phx-value-id={folder.id}
                      data-confirm="Delete this folder and all files inside it?"
                      class="text-rose-400 hover:text-rose-300 cursor-pointer"
                    >
                      Delete
                    </button>
                  </td>
                </tr>

                <tr :for={file <- @files} class="hover:bg-slate-800/30">
                  <td class="px-4 py-2.5">
                    <div class="flex items-center gap-2 min-w-0">
                      <.icon name="hero-document" class="w-4 h-4 text-sky-400 shrink-0" />
                      <span class="font-mono text-slate-100 truncate max-w-xs" title={file.filename}>
                        {file.filename}
                      </span>
                    </div>
                  </td>
                  <td class="px-4 py-2.5 text-right font-mono text-slate-300 whitespace-nowrap">
                    {format_bytes(file.size_bytes)}
                  </td>
                  <td class="px-4 py-2.5 whitespace-nowrap">
                    <%= if file.sha256_verified do %>
                      <span
                        class="inline-flex items-center gap-1 px-2 py-0.5 rounded bg-emerald-500/15 text-emerald-300 font-mono text-[11px]"
                        title={file.sha256}
                      >
                        ✓ {String.slice(file.sha256, 0, 8)}
                      </span>
                    <% else %>
                      <span class="inline-flex items-center gap-1 px-2 py-0.5 rounded bg-amber-500/15 text-amber-300 font-mono text-[11px]">
                        verifying...
                      </span>
                    <% end %>
                  </td>
                  <td class="px-4 py-2.5">
                    <button
                      phx-click="toggle_file_public"
                      phx-value-id={file.id}
                      class={[
                        "px-2 py-0.5 rounded text-[11px] font-medium cursor-pointer",
                        if(file.is_public,
                          do: "bg-emerald-500/15 text-emerald-300",
                          else: "bg-slate-800 text-slate-400"
                        )
                      ]}
                    >
                      {if file.is_public, do: "Public", else: "Private"}
                    </button>
                  </td>
                  <td class="px-4 py-2.5 whitespace-nowrap">
                    <button
                      phx-click="open_expiry"
                      phx-value-id={file.id}
                      class="font-mono text-slate-300 hover:text-sky-300 cursor-pointer underline decoration-slate-700"
                    >
                      {format_expiry(file.expires_at)}
                    </button>
                  </td>
                  <td class="px-4 py-2.5 text-right font-mono text-slate-300">
                    {file.download_count}
                  </td>
                  <td class="px-4 py-2.5 text-right whitespace-nowrap space-x-2">
                    <button
                      phx-click="open_links"
                      phx-value-id={file.id}
                      class="text-sky-400 hover:text-sky-300 cursor-pointer"
                    >
                      Links ({Enum.count(file.share_links, &is_nil(&1.revoked_at))})
                    </button>
                    <button
                      :if={file.is_public}
                      id={"copy-direct-#{file.id}"}
                      phx-hook="CopyToClipboard"
                      data-copy-text={direct_url(@current_domain.host, file.path)}
                      class="text-emerald-400 hover:text-emerald-300 cursor-pointer"
                    >
                      Copy Direct
                    </button>
                    <button
                      phx-click="admin_download"
                      phx-value-id={file.id}
                      class="text-slate-300 hover:text-white cursor-pointer"
                    >
                      Download
                    </button>
                    <button
                      phx-click="delete_file"
                      phx-value-id={file.id}
                      data-confirm="Delete this file from S3?"
                      class="text-rose-400 hover:text-rose-300 cursor-pointer"
                    >
                      Delete
                    </button>
                  </td>
                </tr>

                <tr :if={@folders == [] and @files == []}>
                  <td colspan="7" class="px-4 py-8 text-center text-slate-500">
                    This folder is empty.
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <%!-- Share Links Modal --%>
      <div
        :if={@selected_file}
        class="fixed inset-0 z-50 bg-black/70 backdrop-blur-xs flex items-center justify-center p-4"
      >
        <div class="w-full max-w-2xl bg-slate-900 border border-slate-800 rounded-2xl shadow-2xl overflow-hidden">
          <div class="px-5 py-4 border-b border-slate-800 flex items-center justify-between">
            <div>
              <h3 class="text-sm font-semibold text-white">Share Links</h3>
              <p class="text-xs font-mono text-slate-400">
                {@selected_file.domain.host}/{@selected_file.path}
              </p>
            </div>
            <button
              phx-click="close_links"
              class="text-slate-400 hover:text-white text-sm cursor-pointer"
            >
              ✕
            </button>
          </div>

          <div class="p-5 space-y-5 max-h-[80vh] overflow-y-auto">
            <form
              phx-submit="create_share_link"
              class="grid grid-cols-1 sm:grid-cols-4 gap-2.5 bg-slate-950/60 p-3.5 rounded-xl border border-slate-800"
            >
              <input type="hidden" name="file_id" value={@selected_file.id} />
              <input
                type="text"
                name="label"
                placeholder="Label (optional)"
                class="rounded-lg bg-slate-900 border border-slate-700 px-2.5 py-1.5 text-xs text-white"
              />
              <input
                type="text"
                name="expires_in"
                placeholder="TTL (e.g. 24h, 7d)"
                class="rounded-lg bg-slate-900 border border-slate-700 px-2.5 py-1.5 text-xs text-white"
              />
              <input
                type="number"
                name="max_downloads"
                min="1"
                placeholder="Max downloads"
                class="rounded-lg bg-slate-900 border border-slate-700 px-2.5 py-1.5 text-xs text-white"
              />
              <input
                type="password"
                name="password"
                placeholder="Password (opt)"
                class="rounded-lg bg-slate-900 border border-slate-700 px-2.5 py-1.5 text-xs text-white"
              />
              <div class="sm:col-span-4 flex flex-wrap items-center gap-3">
                <button
                  type="submit"
                  class="flex-1 rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 font-semibold py-1.5 px-4 text-xs cursor-pointer"
                >
                  Create Secure Download Link
                </button>
                <Layouts.inline_status status={@link_status} />
              </div>
            </form>

            <div class="space-y-2">
              <div
                :for={link <- @selected_file.share_links}
                class={[
                  "rounded-lg border p-3 flex flex-col sm:flex-row sm:items-center justify-between gap-2 text-xs",
                  if(link.revoked_at,
                    do: "border-slate-800/50 bg-slate-950/40 opacity-50",
                    else: "border-slate-800 bg-slate-950"
                  )
                ]}
              >
                <div class="min-w-0 space-y-1">
                  <p class="font-mono text-sky-300 truncate">
                    {share_url(@selected_file.domain.host, link.token, @selected_file.filename)}
                  </p>
                  <p class="text-[11px] text-slate-400">
                    <span :if={link.label} class="text-slate-200 mr-2">{link.label}</span>
                    Downloads: {link.download_count}{if link.max_downloads,
                      do: "/#{link.max_downloads}"} · Expires: {format_expiry(link.expires_at)}
                    {if link.password_hash, do: "· 🔒 Password"}
                    {if link.revoked_at, do: "· REVOKED"}
                  </p>
                </div>
                <div :if={is_nil(link.revoked_at)} class="flex items-center gap-2 shrink-0">
                  <button
                    id={"copy-link-#{link.id}"}
                    phx-hook="CopyToClipboard"
                    data-copy-text={
                      share_url(@selected_file.domain.host, link.token, @selected_file.filename)
                    }
                    class="px-2.5 py-1 rounded bg-slate-800 hover:bg-slate-700 text-slate-200 cursor-pointer"
                  >
                    Copy
                  </button>
                  <button
                    phx-click="revoke_share_link"
                    phx-value-id={link.id}
                    class="px-2.5 py-1 rounded bg-rose-500/15 hover:bg-rose-500/25 text-rose-300 cursor-pointer"
                  >
                    Revoke
                  </button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>

      <%!-- Expiry Modal --%>
      <div
        :if={@editing_expiry_file}
        class="fixed inset-0 z-50 bg-black/70 backdrop-blur-xs flex items-center justify-center p-4"
      >
        <div class="w-full max-w-sm bg-slate-900 border border-slate-800 rounded-2xl p-5 space-y-4">
          <div class="flex items-center justify-between">
            <h3 class="text-sm font-semibold text-white">Update File Expiry</h3>
            <button
              phx-click="close_expiry"
              class="text-slate-400 hover:text-white text-sm cursor-pointer"
            >
              ✕
            </button>
          </div>
          <p class="text-xs font-mono text-slate-400 truncate">{@editing_expiry_file.filename}</p>
          <form phx-submit="save_expiry" class="space-y-3">
            <input type="hidden" name="file_id" value={@editing_expiry_file.id} />
            <input
              type="text"
              name="ttl"
              placeholder="e.g. 24h, 7d, 30d, or never"
              required
              class="w-full rounded-lg bg-slate-950 border border-slate-700 px-3 py-2 text-xs text-white"
            />
            <div class="flex flex-wrap items-center gap-3">
              <button
                type="submit"
                class="flex-1 rounded-lg bg-sky-500 hover:bg-sky-400 text-slate-950 font-semibold py-2 px-4 text-xs cursor-pointer"
              >
                Save Expiry
              </button>
              <Layouts.inline_status status={@expiry_status} />
            </div>
          </form>
        </div>
      </div>
    </Layouts.app>
    """
  end
end

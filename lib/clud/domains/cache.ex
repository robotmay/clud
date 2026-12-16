defmodule Clud.Domains.Cache do
  @moduledoc """
  ETS-backed domain lookup cache with periodic refresh for fast host resolution across cluster nodes.
  """

  use GenServer
  import Ecto.Query

  alias Clud.Domains
  alias Clud.Domains.Domain
  alias Clud.Repo

  @table :clud_domains_cache
  @refresh_interval_ms 60_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def lookup(host) when is_binary(host) do
    clean = Domains.normalize_host(host)

    case :ets.whereis(@table) do
      :undefined ->
        Domains.get_domain_by_host(clean)

      _ ->
        case :ets.lookup(@table, clean) do
          [{^clean, domain}] -> domain
          [] -> nil
        end
    end
  end

  def allowed_hosts do
    case :ets.whereis(@table) do
      :undefined ->
        []

      _ ->
        :ets.tab2list(@table)
        |> Enum.map(fn {host, _} -> host end)
    end
  end

  def refresh do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :refresh)
    else
      load_into_ets()
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :set, :public, read_concurrency: true])
    # Best-effort initial load (Repo might not have tables yet during migrations)
    safe_load()
    schedule_refresh()
    {:ok, %{}}
  end

  @impl true
  def handle_call(:refresh, _from, state) do
    safe_load()
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:periodic_refresh, state) do
    safe_load()
    schedule_refresh()
    {:noreply, state}
  end

  defp schedule_refresh do
    Process.send_after(self(), :periodic_refresh, @refresh_interval_ms)
  end

  defp safe_load do
    load_into_ets()
  rescue
    _ -> :ok
  end

  defp load_into_ets do
    domains =
      Repo.all(from d in Domain, where: d.enabled == true)

    new_entries = Enum.map(domains, fn d -> {String.downcase(d.host), d} end)

    if :ets.whereis(@table) != :undefined do
      :ets.delete_all_objects(@table)
      :ets.insert(@table, new_entries)
    end

    :ok
  end
end

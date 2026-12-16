defmodule CludWeb.RateLimiter do
  @moduledoc """
  ETS-backed fixed-window rate limiter for authentication, password-gated links, and upload initiation.
  """

  use GenServer

  @table :clud_rate_limiter
  @cleanup_interval_ms 60_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Increments the counter for `bucket` within `window_seconds`.
  Returns `{:allow, count}` if `count <= limit`, or `{:deny, count}` if exceeded.
  """
  def check(bucket, limit, window_seconds)
      when is_integer(limit) and limit > 0 and is_integer(window_seconds) and window_seconds > 0 do
    if :ets.whereis(@table) == :undefined do
      {:allow, 1}
    else
      now = System.system_time(:second)
      window_id = div(now, window_seconds)
      expires_at = (window_id + 1) * window_seconds
      key = {bucket, window_id}

      count = :ets.update_counter(@table, key, {2, 1}, {key, 0, expires_at})

      if count <= limit do
        {:allow, count}
      else
        {:deny, count}
      end
    end
  end

  def reset do
    if :ets.whereis(@table) != :undefined do
      :ets.delete_all_objects(@table)
    end

    :ok
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [
      :named_table,
      :set,
      :public,
      write_concurrency: true,
      read_concurrency: true
    ])

    schedule_cleanup()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = System.system_time(:second)
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}])
    schedule_cleanup()
    {:noreply, state}
  end

  defp schedule_cleanup do
    Process.send_after(self(), :cleanup, @cleanup_interval_ms)
  end
end

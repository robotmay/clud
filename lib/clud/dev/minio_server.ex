defmodule Clud.Dev.MinioServer do
  @moduledoc """
  Supervises a local MinIO S3-compatible server in development and test environments,
  and guarantees the configured S3 bucket exists before web requests or workers start.
  """

  use GenServer
  require Logger

  alias Clud.Storage

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    cfg = Storage.config()

    if Map.get(cfg, :start_local_minio, false) do
      state = ensure_started!(cfg)
      {:ok, state}
    else
      :ignore
    end
  end

  defp ensure_started!(cfg) do
    port = Map.fetch!(cfg, :minio_port)
    console_port = Map.fetch!(cfg, :minio_console_port)

    daemon_pid =
      if port_open?(port) do
        Logger.info("[Clud.Dev.MinioServer] Existing MinIO detected on 127.0.0.1:#{port}")
        nil
      else
        bin =
          System.find_executable("minio") ||
            Enum.find(["/opt/homebrew/bin/minio", "/usr/local/bin/minio"], &File.exists?/1) ||
            raise "MinIO binary not found. Install minio (`brew install minio/stable/minio`) or set start_local_minio: false."

        data_dir = Path.expand(Map.fetch!(cfg, :minio_data_dir))
        File.mkdir_p!(data_dir)

        args = [
          "server",
          data_dir,
          "--address",
          "127.0.0.1:#{port}",
          "--console-address",
          "127.0.0.1:#{console_port}"
        ]

        env = [
          {"MINIO_ROOT_USER", cfg.access_key_id},
          {"MINIO_ROOT_PASSWORD", cfg.secret_access_key},
          {"MINIO_API_CORS_ALLOW_ORIGIN", "*"}
        ]

        {:ok, pid} = MuonTrap.Daemon.start_link(bin, args, env: env)
        wait_for_live!(port, 80)
        Logger.info("[Clud.Dev.MinioServer] MinIO ready at http://127.0.0.1:#{port}")
        pid
      end

    Storage.ensure_bucket!()
    %{daemon_pid: daemon_pid}
  end

  defp port_open?(port) do
    case :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 150) do
      {:ok, sock} ->
        :gen_tcp.close(sock)
        true

      _ ->
        false
    end
  end

  defp wait_for_live!(port, 0) do
    raise "Timed out waiting for MinIO to become healthy on 127.0.0.1:#{port}"
  end

  defp wait_for_live!(port, attempts) do
    url = "http://127.0.0.1:#{port}/minio/health/live"

    case Req.get(url: url, receive_timeout: 500, retry: false) do
      {:ok, %{status: 200}} ->
        :ok

      _ ->
        Process.sleep(100)
        wait_for_live!(port, attempts - 1)
    end
  end
end

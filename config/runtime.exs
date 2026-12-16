import Config

trim_non_empty = fn name ->
  case System.get_env(name) do
    raw when is_binary(raw) ->
      trimmed = String.trim(raw)
      if trimmed == "", do: nil, else: trimmed

    _ ->
      nil
  end
end

if System.get_env("PHX_SERVER") in ~w(true 1 TRUE yes) do
  config :clud, CludWeb.Endpoint, server: true
end

port = String.to_integer(trim_non_empty.("PORT") || "4000")
config :clud, CludWeb.Endpoint, http: [port: port]

if sync_max = trim_non_empty.("CLUD_SYNC_VERIFY_MAX_BYTES") do
  case Integer.parse(sync_max) do
    {bytes, ""} when bytes >= 0 ->
      config :clud, sync_verify_max_bytes: bytes

    _ ->
      :ok
  end
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :clud, Clud.Repo,
    url: database_url,
    pool_size: String.to_integer(trim_non_empty.("POOL_SIZE") || "15"),
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = trim_non_empty.("PHX_HOST") || "localhost"

  config :clud, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  s3_region = trim_non_empty.("HETZNER_S3_REGION") || "nbg1"

  s3_endpoint =
    trim_non_empty.("HETZNER_S3_ENDPOINT") || "https://#{s3_region}.your-objectstorage.com"

  config :clud, :storage,
    endpoint: s3_endpoint,
    public_endpoint: trim_non_empty.("HETZNER_S3_PUBLIC_ENDPOINT") || s3_endpoint,
    region: s3_region,
    bucket: trim_non_empty.("HETZNER_S3_BUCKET") || "",
    access_key_id: trim_non_empty.("HETZNER_S3_ACCESS_KEY") || "",
    secret_access_key: trim_non_empty.("HETZNER_S3_SECRET_KEY") || "",
    path_style: true,
    start_local_minio: false

  bootstrap_admin =
    with email when is_binary(email) <- trim_non_empty.("BOOTSTRAP_ADMIN_EMAIL"),
         password when is_binary(password) <- trim_non_empty.("BOOTSTRAP_ADMIN_PASSWORD") do
      [email: email, password: password]
    else
      _ -> nil
    end

  config :clud,
    primary_host: String.downcase(host),
    bootstrap_admin: bootstrap_admin

  config :clud, CludWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    check_origin: {CludWeb.Plugs.DomainResolver, :allowed_origin?, []},
    secret_key_base: secret_key_base
end

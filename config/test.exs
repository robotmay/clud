import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :clud, Clud.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "clud_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :clud, CludWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "p56PEd42ohrpY9fPeYa9Es6tm6tH1k19WMMjX+Fe/gwL42pg34hJDqfQ3F7t30BR",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :bcrypt_elixir, :log_rounds, 4

config :clud, Oban, testing: :manual
config :clud, skip_boot_seed: true

config :clud, :storage,
  endpoint: "http://127.0.0.1:9022",
  public_endpoint: "http://127.0.0.1:9022",
  region: "us-east-1",
  bucket: "clud-test",
  access_key_id: "cludtestadmin",
  secret_access_key: "cludtestsecret",
  path_style: true,
  start_local_minio: true,
  minio_port: 9022,
  minio_console_port: 9023,
  minio_data_dir: "tmp/minio_test"

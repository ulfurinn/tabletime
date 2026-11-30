import Config

config :table_time, token_signing_secret: "gyBcrLkhKkoiNEjvZhkw5kd4gagtCSGv"
config :bcrypt_elixir, log_rounds: 1
config :table_time, Oban, testing: :manual

config :table_time, :discord,
  token: "test-bot-token",
  client_id: "test-client-id",
  client_secret: "test-client-secret"

# Discord REST calls go to Req.Test stubs.
config :table_time, TableTime.Discord.API,
  req_options: [plug: {Req.Test, TableTime.Discord.API}, retry: false]

config :ash,
  policies: [show_policy_breakdowns?: true],
  keyset_signing_secret: "x1yUblj0+hYxtze4DhAoVQs/Vn8Emq22au7P7Vi+UY8",
  disable_async?: true

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :table_time, TableTime.Repo,
  hostname: "localhost",
  database: "table_time_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :table_time, TableTimeWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "dzAC7y8o/GABVBg5Q4p2AOzRGIQMfqTnM67BO++DuxKHvfUN3+WtzFubs/R6DD4h",
  server: false

# In test we don't send emails
config :table_time, TableTime.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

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

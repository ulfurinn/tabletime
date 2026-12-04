# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :elixir, :time_zone_database, Tz.TimeZoneDatabase

config :ash_oban, pro?: false

# How many days ahead the nights of a series are booked.
config :table_time, TableTime.Scheduling.Series, horizon_days: 56

config :table_time, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  # Queues are set in runtime.exs, per role (web or bot). Config deep-merges
  # keyword lists, so queues listed here would be added to both roles.
  # Jobs take seconds. One left behind by a killed node holds back its
  # session's next ones until it's rescued.
  lifeline: [rescue_after: {10, :minutes}],
  pruner: [max_age: {1, :day}],
  repo: TableTime.Repo,
  cron: [crontab: []]

# These enable behaviors that will become the default in the next major
# version of Ash. Setting them now opts your application into the new
# behavior and ensures a seamless upgrade. See the backwards compatibility
# guide for an explanation of each setting:
# https://hexdocs.pm/ash/backwards-compatibility-config.html
config :ash,
  allow_forbidden_field_for_relationships_by_default: true,
  include_embedded_source_by_default?: false,
  show_keysets_for_all_actions?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false],
  keep_read_action_loads_when_loading?: false,
  default_actions_require_atomic?: true,
  read_action_after_action_hooks_in_order?: true,
  bulk_actions_default_to_errors?: true,
  transaction_rollback_on_error?: true,
  redact_sensitive_values_in_errors?: true,
  default_string_length_count: :codepoints,
  infer_generic_action_reactors?: false,
  many_to_many_destroy_destination_on_match?: true,
  known_types: [AshPostgres.Timestamptz, AshPostgres.TimestamptzUsec]

config :spark,
  formatter: [
    remove_parens?: true,
    "Ash.Resource": [
      section_order: [
        :authentication,
        :token,
        :user_identity,
        :postgres,
        :resource,
        :code_interface,
        :actions,
        :policies,
        :pub_sub,
        :preparations,
        :changes,
        :validations,
        :multitenancy,
        :attributes,
        :relationships,
        :calculations,
        :aggregates,
        :identities
      ]
    ],
    "Ash.Domain": [section_order: [:resources, :policies, :authorization, :domain, :execution]]
  ]

config :table_time, TableTime.Repo,
  migration_primary_key: [type: :binary_id],
  migration_foreign_key: [type: :binary_id],
  migration_timestamps: [type: :utc_datetime_usec]

config :table_time,
  ecto_repos: [TableTime.Repo],
  generators: [timestamp_type: :utc_datetime_usec, binary_id: true],
  ash_domains: [TableTime.Accounts, TableTime.Scheduling]

# Configure the endpoint
config :table_time, TableTimeWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: TableTimeWeb.ErrorHTML, json: TableTimeWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: TableTime.PubSub,
  live_view: [signing_salt: "6ebi8gId"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :table_time, TableTime.Mailer, adapter: Swoosh.Adapters.Local

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Nostrum holds the Discord gateway connection. No voice, and only the guild
# cache: it has the roles that members' permissions are computed from.
config :nostrum,
  ffmpeg: nil,
  youtubedl: nil,
  streamlink: nil,
  caches: %{
    members: Nostrum.Cache.MemberCache.NoOp,
    users: Nostrum.Cache.UserCache.NoOp,
    presences: Nostrum.Cache.PresenceCache.NoOp
  }

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

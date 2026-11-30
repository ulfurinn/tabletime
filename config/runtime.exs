import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/table_time start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :table_time, TableTimeWeb.Endpoint, server: true
end

config :table_time, TableTimeWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Each Discord gateway connection must be open on exactly one node, and the
# Discord REST rate limits apply to the whole bot token. So in prod a single
# `bot` pod (BOT_ENABLED=true) runs the gateway and the `discord` queue, and
# `web` pods only enqueue to it. Locally one node does both.
bot_enabled? =
  System.get_env("BOT_ENABLED", if(config_env() == :dev, do: "true", else: "false")) in ~w(true 1)

config :table_time, bot_enabled?: bot_enabled?

config :table_time, Oban,
  queues:
    (case {config_env(), bot_enabled?} do
       {:prod, true} -> [discord: 5]
       {:prod, false} -> [default: 10]
       _ -> [default: 10, discord: 5]
     end)

# Where the bot registers its slash commands: globally, or (in dev, where
# changes should show at once) in each server of DEV_GUILD_IDS.
default_scope = if config_env() == :dev, do: "guilds", else: "global"

config :table_time, :discord_commands,
  scope:
    (case System.get_env("COMMAND_SCOPE", default_scope) do
       "global" -> :global
       "guilds" -> :guilds
     end),
  guild_ids:
    System.get_env("DEV_GUILD_IDS", "")
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.to_integer()))

# Discord application credentials: the prod app in the cluster, the dev app
# locally. Never use the prod token locally (see the README). Tests use fixed
# values from config/test.exs and stub Discord.
if config_env() != :test do
  config :table_time, :discord,
    token: System.get_env("DISCORD_TOKEN"),
    client_id: System.get_env("DISCORD_CLIENT_ID"),
    client_secret: System.get_env("DISCORD_CLIENT_SECRET")
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :table_time, TableTimeWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/table_time_web/router\.ex$"E,
        ~r"lib/table_time_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # The CA of the CloudNativePG cluster, mounted from its `-ca` secret.
  ssl =
    case System.get_env("DATABASE_CA_CERT") do
      nil -> false
      cacertfile -> [verify: :verify_peer, cacertfile: cacertfile]
    end

  config :table_time, TableTime.Repo,
    ssl: ssl,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # The only source of the public host: absolute URLs (OAuth callbacks, feed
  # links, links in Discord messages) come from the endpoint, never hardcoded.
  host = System.get_env("PHX_HOST") || raise "environment variable PHX_HOST is missing."

  # Hosts LiveView accepts sockets from. During a domain move, list both the
  # old and the new host.
  allowed_hosts =
    System.get_env("PHX_ALLOWED_HOSTS", host)
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)

  # Nodes find each other through a headless Service over all pods. They're
  # named table_time@<pod IP> (rel/env.sh.eex) and share RELEASE_COOKIE.
  topologies =
    case System.get_env("CLUSTER_SERVICE") do
      nil ->
        []

      service ->
        [
          k8s: [
            strategy: Cluster.Strategy.Kubernetes.DNS,
            config: [service: service, application_name: "table_time"]
          ]
        ]
    end

  config :table_time, :cluster_topologies, topologies

  config :table_time, TableTimeWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: Enum.map(allowed_hosts, &"//#{&1}"),
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  config :ash,
    keyset_signing_secret:
      :crypto.mac(
        :hmac,
        :sha256,
        System.get_env("SECRET_KEY_BASE") ||
          raise("environment variable SECRET_KEY_BASE is missing"),
        "ash keyset signing"
      )

  config :table_time,
    token_signing_secret:
      System.get_env("TOKEN_SIGNING_SECRET") ||
        raise("Missing environment variable `TOKEN_SIGNING_SECRET`!")

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :table_time, TableTimeWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :table_time, TableTimeWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :table_time, TableTime.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end

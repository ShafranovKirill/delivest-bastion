import Config

config :bastion,
  managed_postgres_backups: System.get_env("MANAGED_POSTGRES_BACKUP_ENABLED") == "true"

fleet_number = fn name, default ->
  case Integer.parse(System.get_env(name, "")) do
    {value, ""} when value > 0 -> value
    _ -> default
  end
end

config :bastion, :fleet,
  metrics_seconds: fleet_number.("MANAGED_METRICS_STALE_SECONDS", 90),
  cpu_percent: fleet_number.("MANAGED_CPU_WARNING_PERCENT", 90),
  ram_kib: fleet_number.("MANAGED_RAM_WARNING_KIB", 524_288),
  disk_kib: fleet_number.("MANAGED_DISK_WARNING_KIB", 5_242_880),
  backup_seconds: fleet_number.("MANAGED_BACKUP_WARNING_SECONDS", 129_600),
  notify: System.get_env("MANAGED_FLEET_ALERTS_ENABLED") == "true"

if verifier = System.get_env("MANAGED_RECOVERY_DRILL_SSH_CONFIG") do
  config :bastion, recovery_drill_ssh_config: verifier
end

if key = System.get_env("DELIVEST_DNS_ENCRYPTION_KEY") do
  config :bastion, dns_encryption_key: key
end

if installer_url = System.get_env("DELIVEST_NODE_INSTALLER_URL") do
  config :bastion,
    node_installer: %{
      installer_url: installer_url,
      installer_sha256: System.get_env("DELIVEST_NODE_INSTALLER_SHA256"),
      archive_url: System.get_env("DELIVEST_NODE_ARCHIVE_URL"),
      archive_sha256: System.get_env("DELIVEST_NODE_ARCHIVE_SHA256"),
      version: System.get_env("DELIVEST_NODE_VERSION"),
      bastion_url: System.get_env("DELIVEST_BASTION_URL"),
      cert_email: System.get_env("DELIVEST_CERT_EMAIL")
    }
end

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
#     PHX_SERVER=true bin/bastion start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :bastion, BastionWeb.Endpoint, server: true
end

config :bastion, BastionWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :bastion, BastionWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/bastion_web/router\.ex$",
        ~r"lib/bastion_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() != :test do
  for {key, env} <- [
        agent_token: "AGENT_TOKEN",
        admin_login: "ADMIN_LOGIN",
        admin_password: "ADMIN_PASSWORD",
        telegram_bot_token: "TELEGRAM_BOT_TOKEN",
        telegram_chat_id: "TELEGRAM_CHAT_ID",
        telegram_login_chat_id: "TELEGRAM_LOGIN_CHAT_ID"
      ],
      value = System.get_env(env),
      value not in [nil, ""] do
    config :bastion, [{key, value}]
  end
end

if config_env() != :test do
  config :bastion, :storage,
    url: System.get_env("S3_URL", "http://s3:8333"),
    bucket: System.get_env("S3_BUCKET", "backups"),
    access_key: System.get_env("S3_ACCESS_KEY"),
    secret_key: System.get_env("S3_SECRET_KEY")

  managed_storage =
    case System.get_env("MANAGED_BACKUP_STORAGE", "primary") do
      "primary" -> :primary
      "offsite" -> :offsite
      other -> raise "unsupported MANAGED_BACKUP_STORAGE: #{inspect(other)}"
    end

  config :bastion, :managed_backup_storage, managed_storage

  if System.get_env("OFFSITE_S3_URL") not in [nil, ""] do
    config :bastion, :offsite_storage,
      url: System.get_env("OFFSITE_S3_URL"),
      bucket: System.get_env("OFFSITE_S3_BUCKET", "bastion-backups"),
      region: System.get_env("OFFSITE_S3_REGION", "us-east-1"),
      access_key: System.get_env("OFFSITE_S3_ACCESS_KEY"),
      secret_key: System.get_env("OFFSITE_S3_SECRET_KEY")
  end
end

if config_env() == :prod do
  for env <- ["AGENT_TOKEN", "ADMIN_PASSWORD"], System.get_env(env) in [nil, ""] do
    raise "environment variable #{env} is missing"
  end

  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :bastion, Bastion.Repo,
    # ssl: true,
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

  host = System.get_env("PHX_HOST") || "example.com"

  transport =
    case System.get_env("TELEGRAM_TRANSPORT", "polling") do
      "webhook" -> :webhook
      "polling" -> :polling
      value -> raise "unsupported TELEGRAM_TRANSPORT: #{inspect(value)}"
    end

  config :bastion,
    telegram_transport: transport,
    telegram_webhook_url: "https://#{host}/telegram/webhook"

  config :bastion, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :bastion, BastionWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :bastion, BastionWeb.Endpoint,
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
  #     config :bastion, BastionWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end

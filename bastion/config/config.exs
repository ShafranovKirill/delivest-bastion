# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :bastion,
  ecto_repos: [Bastion.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

config :phoenix,
       :filter_parameters,
       ~w(contact_search password private_key token credential secret reg_password regru_password x-delivest-node-token yandex_token new_yandex_token admin_password)

# Configure the endpoint
config :bastion, BastionWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: BastionWeb.ErrorHTML, json: BastionWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Bastion.PubSub,
  live_view: [signing_salt: "AMyVz3iM"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  shadcn: [
    args:
      ~w(js/shadcn/widgets.jsx --bundle --format=esm --target=es2022 --minify --outdir=../priv/static/assets/js),
    cd: Path.expand("../assets", __DIR__)
  ],
  bastion: [
    args:
      ~w(js/app.js js/theme-bootstrap.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.0",
  bastion: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :bastion, Oban,
  engine: Oban.Engines.Basic,
  repo: Bastion.Repo,
  queues: [
    checks: 2,
    public_checks: 20,
    node_checks: 10,
    incident_delivery: 10,
    backups: 1,
    push: 2,
    telegram: 1,
    managed_rollout: 1,
    recovery: 1,
    provisioning: 1
  ],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 86_400},
    {Oban.Plugins.Cron,
     crontab: [
       {"* * * * *", Bastion.Checks.Worker},
       {"* * * * *", Bastion.Instances.ExpireWorker},
       {"* * * * *", Bastion.Nodes.DispatchWorker},
       {"* * * * *", Bastion.ManagedRollout.Worker},
       {"*/5 * * * *", Bastion.PaymentReminderWorker},
       {"0 0 * * *", Bastion.Backups.Worker},
       {"30 0 * * *", Bastion.Snapshots.Worker},
       {"0 2,6,10,14,18,22 * * *", Bastion.ManagedSnapshots.DatabaseWorker},
       {"0 4 * * 1", Bastion.ManagedSnapshots.RestoreDrillWorker},
       {"30 0 * * *", Bastion.Metrics.PruneWorker}
     ]}
  ]

config :bastion,
  admin_login: "admin",
  offline_after_seconds: 120

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

defmodule BastionWeb.Router do
  use BastionWeb, :router

  import BastionWeb.Auth, only: [require_admin: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {BastionWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :session_json do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
  end

  pipeline :admin do
    plug :require_admin
  end

  pipeline :landing_json do
    plug :accepts, ["json"]
  end

  scope "/api/landing", BastionWeb do
    pipe_through :landing_json
    get "/config", LandingController, :config
    post "/events", LandingController, :event
    post "/leads", LandingController, :lead
  end

  scope "/", BastionWeb do
    pipe_through :browser

    get "/login", SessionController, :new
    post "/login", SessionController, :create
    get "/login/code", SessionController, :code
    post "/login/code", SessionController, :verify
    delete "/logout", SessionController, :delete
  end

  scope "/telegram", BastionWeb do
    post "/webhook", TelegramController, :create
  end

  scope "/agent", BastionWeb do
    put "/backups/:id", BackupController, :upload
    get "/backups/:id/file", BackupController, :file
    put "/backups/snapshots/:id", SnapshotController, :upload
  end

  scope "/node", BastionWeb do
    pipe_through :landing_json
    post "/register", NodeRegistrationController, :create
  end

  scope "/command", BastionWeb do
    pipe_through [:session_json, :admin]
    get "/search", CommandController, :search
  end

  scope "/push", BastionWeb do
    pipe_through [:session_json, :admin]

    post "/subscriptions", PushController, :create
    delete "/subscriptions", PushController, :delete
  end

  scope "/", BastionWeb do
    pipe_through [:browser, :admin]

    get "/backups/:id/download", BackupController, :download
    get "/backups/snapshots/:id/download", SnapshotController, :download

    live_session :admin, on_mount: [{BastionWeb.Auth, :require_admin}] do
      live "/", OverviewLive, :index
      live "/monitoring", MonitoringLive, :monitor
      live "/monitoring/checks", MonitoringLive, :checks
      live "/monitoring/incidents", MonitoringLive, :incidents
      live "/settings/notifications", MonitoringLive, :notifications
      live "/settings/monitoring", MonitoringLive, :settings
      live "/operations/:id", OperationsLive, :show
      live "/monitoring/incidents/:id", IncidentLive, :show
      live "/instances", InstanceLive.Index, :index
      live "/instances/:id", InstanceLive.Show, :show
      live "/instances/:id/move", InstanceLive.Move, :show
      live "/instances/:id/client", InstanceLive.Show, :client
      live "/instances/:id/state", InstanceLive.Show, :state
      live "/instances/:id/errors", InstanceLive.Show, :errors
      live "/instances/:id/updates", InstanceLive.Show, :updates
      live "/instances/:id/logs", InstanceLive.Show, :logs
      live "/instances/:id/backups", InstanceLive.Show, :backups
      live "/instances/:id/history", InstanceLive.Show, :history
      live "/instances/:id/settings", InstanceLive.Show, :settings
      live "/instances/:id/placement", InstanceLive.Show, :placement
      live "/nodes", NodeLive.Index, :index
      live "/nodes/:id", NodeLive.Show, :show
      live "/nodes/:id/placements", NodeLive.Show, :placements
      live "/nodes/:id/metrics", NodeLive.Show, :metrics
      live "/nodes/:id/history", NodeLive.Show, :history
      live "/nodes/:id/settings", NodeLive.Show, :settings
      live "/domains", DomainLive.Index, :index
      live "/domains/:id", DomainLive.Show, :show
      live "/operations", OperationsLive, :index
      live "/leads", LeadLive, :index
      live "/leads/:id", LeadLive, :show
      live "/landing", LandingLive, :index
      live "/landing/visits", LandingLive, :visits
      live "/landing/sources", LandingLive, :sources
      live "/landing/advertising", LandingLive, :advertising
      live "/landing/settings", LandingLive, :settings
      live "/landing/links", LinkLive, :index
      live "/landing/links/new", LinkLive, :new
      live "/landing/links/:id", LinkLive, :show
      live "/settings/s3", BackupStorageLive, :index
    end
  end
end

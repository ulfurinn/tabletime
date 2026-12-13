defmodule TableTimeWeb.Router do
  use TableTimeWeb, :router

  use AshAuthentication.Phoenix.Router

  import AshAuthentication.Plug.Helpers

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {TableTimeWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :load_from_session
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug :load_from_bearer
    plug :set_actor, :user
  end

  # k8s probes: no pipeline, so no session or content negotiation.
  scope "/", TableTimeWeb do
    get "/healthz", HealthController, :live
    get "/readyz", HealthController, :ready
  end

  # Calendar feeds, for any client with the link: no pipeline either. Their
  # paths are permanent, and secret, so they aren't logged.
  scope "/ics", TableTimeWeb do
    get "/g/:file", FeedController, :guild, log: false
    get "/u/:file", FeedController, :user, log: false
  end

  scope "/", TableTimeWeb do
    pipe_through :browser

    ash_authentication_live_session :public do
      live "/", HomeLive
    end

    # Each LiveView here mounts LiveUserAuth (sign-in required) and, under
    # /g/:guild_id, GuildScope (membership required) itself.
    ash_authentication_live_session :guild do
      live "/g/:guild_id", SessionLive.Index
      live "/g/:guild_id/sessions/new", SessionLive.Form, :new
      # Before `:id`, which would otherwise take "new-poll" as an ID.
      live "/g/:guild_id/sessions/new-poll", SessionLive.PollForm, :new
      live "/g/:guild_id/sessions/:id", SessionLive.Show
      live "/g/:guild_id/sessions/:id/edit", SessionLive.Form, :edit
      live "/g/:guild_id/sessions/:id/poll", SessionLive.PollForm, :open
      live "/g/:guild_id/series", SeriesLive.Index
      live "/g/:guild_id/series/new", SeriesLive.Form, :new
      live "/g/:guild_id/series/:id", SeriesLive.Show
      live "/g/:guild_id/series/:id/edit", SeriesLive.Form, :edit
      live "/g/:guild_id/venues", VenueLive.Index
      live "/g/:guild_id/settings", GuildLive.Settings
      live "/me", UserLive.Settings
    end
  end

  scope "/", TableTimeWeb do
    pipe_through :browser

    auth_routes AuthController, TableTime.Accounts.User, path: "/auth"

    sign_out_route AuthController, "/sign-out",
      overrides: [TableTimeWeb.AuthOverrides, AshAuthentication.Phoenix.Overrides.Default]

    # The sign-in page lists the strategies, which is just "Log in with
    # Discord".
    sign_in_route auth_routes_prefix: "/auth",
                  on_mount: [{TableTimeWeb.LiveUserAuth, :live_no_user}],
                  overrides: [
                    TableTimeWeb.AuthOverrides,
                    AshAuthentication.Phoenix.Overrides.Default
                  ]
  end

  # Other scopes may use custom stacks.
  # scope "/api", TableTimeWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:table_time, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: TableTimeWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end

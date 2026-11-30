defmodule TableTime.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    discord_token = Application.get_env(:table_time, :discord, [])[:token]
    bot_enabled? = Application.get_env(:table_time, :bot_enabled?, false)
    topologies = Application.get_env(:table_time, :cluster_topologies, [])

    children = [
      TableTimeWeb.Telemetry,
      TableTime.Repo,
      {Oban, oban_config(Application.fetch_env!(:table_time, Oban))},
      # Start a worker by calling: TableTime.Worker.start_link(arg)
      # {TableTime.Worker, arg},
      # Start to serve requests, typically the last entry
      # Connects web and bot nodes, so that what happens on one reaches the
      # LiveViews on the other through PubSub.
      {Cluster.Supervisor, [topologies, [name: TableTime.ClusterSupervisor]]},
      {Phoenix.PubSub, name: TableTime.PubSub},
      TableTimeWeb.Endpoint,
      {AshAuthentication.Supervisor, [otp_app: :table_time]},
      TableTime.Discord.Drafts
      | TableTime.Discord.Bot.children(bot_enabled?, discord_token)
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: TableTime.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc """
  The Oban config with AshOban's schedules added. `require?: false` because a
  node only has its own role's queues, while the triggers use all of them.
  """
  def oban_config(base) do
    AshOban.config(Application.fetch_env!(:table_time, :ash_domains), base, require?: false)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TableTimeWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end

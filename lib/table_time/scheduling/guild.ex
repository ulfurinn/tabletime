defmodule TableTime.Scheduling.Guild do
  @moduledoc """
  A Discord server that has the bot. It's the tenant of every other
  scheduling resource, so it's global itself.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshOban]

  alias TableTime.Discord.CatchUp
  alias TableTime.Discord.JobResult

  postgres do
    table "guilds"
    repo TableTime.Repo
  end

  oban do
    triggers do
      # Run by `TableTime.Discord.Guilds` and setup; one waiting is enough.
      trigger :catch_up_events do
        action :catch_up_events
        read_action :for_triggers
        queue :discord
        scheduler_cron false
        max_attempts 5
        worker_opts unique: [period: :infinity, states: [:available, :scheduled, :retryable]]
        worker_module_name __MODULE__.CatchUpEvents.Worker
        scheduler_module_name __MODULE__.CatchUpEvents.Scheduler
        where expr(active? and not is_nil(booking_channel_id))
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Every guild, for AshOban."
      pagination keyset?: true, required?: false
    end

    # Calls Discord: a generic action, without a transaction.
    action :catch_up_events do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> CatchUp.run()
        |> JobResult.to_action()
      end
    end

    create :provision do
      description "Records a Discord server the bot is in, or refreshes its name."
      accept [:discord_id, :name]
      upsert? true
      upsert_identity :unique_discord_id
      upsert_fields [:name, :active?, :updated_at]
      change set_attribute(:active?, true)
    end

    update :update_settings do
      accept [
        :default_timezone,
        :late_change_window_hours,
        :series_discord_lookahead,
        :nudge_days_before
      ]

      validate {TableTime.Validations.TimeZone, attribute: :default_timezone}
    end

    update :setup do
      description "Chooses the booking channel and the time zone; see `/tabletime-setup`."
      require_atomic? false
      accept [:booking_channel_id, :default_timezone]
      require_attributes [:booking_channel_id, :default_timezone]
      validate {TableTime.Validations.TimeZone, attribute: :default_timezone}
      change TableTime.Scheduling.Changes.RequestUpcomingSyncs

      change after_action(fn _changeset, guild, _context ->
               AshOban.run_trigger(guild, :catch_up_events)
               {:ok, guild}
             end)
    end

    update :deactivate do
      description "The bot was removed from the server. Its data stays, but nobody can use it."
      change set_attribute(:active?, false)
    end

    update :rotate_ics_token do
      require_atomic? false
      change set_attribute(:ics_token, &TableTime.RandomToken.generate/0)
    end
  end

  policies do
    # AshOban's own jobs.
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if expr(active? and exists(memberships, user_id == ^actor(:id)))
    end

    policy action([:update_settings, :rotate_ics_token]) do
      authorize_if expr(
                     active? and exists(memberships, user_id == ^actor(:id) and manage_events?)
                   )
    end

    policy action(:setup) do
      authorize_if expr(active? and exists(memberships, user_id == ^actor(:id) and manage_guild?))
    end

    # `provision` and `deactivate` have no policy: only the login sync and the bot run them.
  end

  # See `TableTime.Scheduling.topic/2`.
  pub_sub do
    module Phoenix.PubSub
    name TableTime.PubSub
    prefix "guild"

    publish :rotate_ics_token, [:id, "feed"]
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :discord_id, :integer do
      allow_nil? false
      public? true
    end

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :booking_channel_id, :integer do
      public? true
    end

    attribute :default_timezone, :string do
      allow_nil? false
      default "Etc/UTC"
      public? true
    end

    attribute :late_change_window_hours, :integer do
      description "A time or venue change or a cancellation this close to the start is a late change."
      allow_nil? false
      default 24
      constraints min: 0
      public? true
    end

    attribute :series_discord_lookahead, :integer do
      description "How many upcoming nights of each series are posted on Discord."
      allow_nil? false
      default 2
      constraints min: 1, max: 10
      public? true
    end

    attribute :nudge_days_before, :integer do
      description "How many days ahead the channel is asked to find a host for a night."
      allow_nil? false
      default 3
      constraints min: 1, max: 14
      public? true
    end

    attribute :active?, :boolean do
      allow_nil? false
      default true
      public? true
    end

    attribute :ics_token, :string do
      allow_nil? false
      default &TableTime.RandomToken.generate/0
      sensitive? true
    end

    timestamps()
  end

  relationships do
    has_many :memberships, TableTime.Accounts.GuildMembership
  end

  calculations do
    calculate :set_up?, :boolean, expr(not is_nil(booking_channel_id)) do
      description "Whether `/tabletime-setup` has been run."
    end
  end

  identities do
    identity :unique_discord_id, [:discord_id]
    identity :unique_ics_token, [:ics_token]
  end

  # Lets callers pass a guild struct as `tenant:`; the tenant value itself is
  # the guild's id, which is what `guild_id` attributes hold.
  defimpl Ash.ToTenant do
    def to_tenant(%{id: id}, _resource), do: id
  end
end

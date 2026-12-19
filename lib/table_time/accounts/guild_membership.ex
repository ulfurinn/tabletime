defmodule TableTime.Accounts.GuildMembership do
  @moduledoc """
  A user's membership in a guild, as Discord last reported it: their nickname,
  roles, and whether they may moderate events.

  Not multitenant: login syncs a user's memberships across all their guilds
  at once, and the server switcher lists them.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshOban]

  alias TableTime.Discord.JobResult
  alias TableTime.Discord.MembershipRefresh

  postgres do
    table "guild_memberships"
    repo TableTime.Repo

    references do
      reference :user, on_delete: :delete
      reference :guild, on_delete: :delete
    end
  end

  oban do
    triggers do
      # Hourly, so that memberships the bot created get their permissions
      # soon; each is refreshed once a day.
      trigger :refresh do
        action :refresh
        read_action :for_triggers
        queue :discord
        scheduler_queue :discord
        scheduler_cron "0 * * * *"
        max_attempts 3
        worker_module_name __MODULE__.Refresh.Worker
        scheduler_module_name __MODULE__.Refresh.Scheduler
        where expr(synced_at < ago(1, :day) and guild.active?)
      end
    end
  end

  actions do
    defaults [:read, :destroy]

    read :for_triggers do
      description "Every membership, for AshOban's scheduler."
      pagination keyset?: true, required?: false
    end

    action :refresh do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> MembershipRefresh.run()
        |> JobResult.to_action()
      end
    end

    create :sync do
      description "Records or refreshes a membership from Discord."
      accept [:user_id, :guild_id, :nickname, :roles, :manage_events?, :manage_guild?]
      upsert? true
      upsert_identity :unique_user_guild
      upsert_fields [:nickname, :roles, :manage_events?, :manage_guild?, :synced_at, :updated_at]
      change set_attribute(:synced_at, &DateTime.utc_now/0)
    end

    create :sync_profile do
      description """
      Records what Discord says about a member where it doesn't include their
      permissions. A new membership counts as long out of date, so the next
      refresh computes them.
      """

      accept [:user_id, :guild_id, :nickname, :roles]
      upsert? true
      upsert_identity :unique_user_guild
      upsert_fields [:nickname, :roles, :updated_at]
      change set_attribute(:synced_at, ~U[1970-01-01 00:00:00.000000Z])
    end
  end

  policies do
    # AshOban's own jobs.
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if expr(user_id == ^actor(:id))
    end

    # `sync`, `sync_profile`, `refresh` and `destroy` have no policy: only the login sync
    # and the bot run them.
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :nickname, :string do
      public? true
    end

    attribute :roles, {:array, :string} do
      description "Discord role IDs."
      allow_nil? false
      default []
      public? true
    end

    attribute :manage_events?, :boolean do
      description "Whether the user can moderate sessions and venues in this guild."
      allow_nil? false
      default false
      public? true
    end

    attribute :manage_guild?, :boolean do
      description "Whether the user can set Table Time up in this guild."
      allow_nil? false
      default false
      public? true
    end

    attribute :synced_at, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :user, TableTime.Accounts.User do
      allow_nil? false
      public? true
    end

    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :unique_user_guild, [:user_id, :guild_id]
  end
end

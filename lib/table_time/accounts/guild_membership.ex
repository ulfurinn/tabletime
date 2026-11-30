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
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "guild_memberships"
    repo TableTime.Repo

    references do
      reference :user, on_delete: :delete
      reference :guild, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy]

    create :sync do
      description "Records or refreshes a membership from Discord."
      accept [:user_id, :guild_id, :nickname, :roles, :manage_events?]
      upsert? true
      upsert_identity :unique_user_guild
      upsert_fields [:nickname, :roles, :manage_events?, :synced_at, :updated_at]
      change set_attribute(:synced_at, &DateTime.utc_now/0)
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if expr(user_id == ^actor(:id))
    end

    # `sync` and `destroy` have no policy: only the login sync runs them.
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

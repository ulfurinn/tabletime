defmodule TableTime.Scheduling.Venue do
  @moduledoc """
  A place sessions happen: a game café, a club, someone's home. The address
  is optional; without one, only the name is shown.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  postgres do
    table "venues"
    repo TableTime.Repo

    custom_indexes do
      index [:guild_id]
    end

    references do
      reference :guild, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :create do
      primary? true
      accept [:name, :address]
    end

    update :update do
      primary? true
      require_atomic? false
      accept [:name, :address]
      change TableTime.Scheduling.Changes.TouchVenueSessions
    end

    destroy :merge do
      description "Merges a duplicate into another venue: its sessions move there, then it's deleted."
      require_atomic? false
      transaction? true
      argument :into_id, :uuid, allow_nil?: false
      change TableTime.Scheduling.Changes.MergeVenue
    end
  end

  # Attribute multitenancy: every row carries `guild_id`, Ash fills it in from
  # the tenant on create, filters every query by it, and refuses queries
  # without a tenant.
  policies do
    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action_type([:update, :destroy]) do
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end
  end

  # Every successful action broadcasts an `%Ash.Notifier.Notification{}` on
  # "guild:<guild_id>:venues" (see `TableTime.Scheduling.topic/2`), after the
  # transaction commits. LiveViews subscribe to it to refresh.
  pub_sub do
    module Phoenix.PubSub
    name TableTime.PubSub
    prefix "guild"

    publish_all :create, [:guild_id, "venues"]
    publish_all :update, [:guild_id, "venues"]
    publish_all :destroy, [:guild_id, "venues"]
  end

  multitenancy do
    strategy :attribute
    attribute :guild_id
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
      constraints trim?: true, min_length: 1
    end

    attribute :address, :string do
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end
  end
end

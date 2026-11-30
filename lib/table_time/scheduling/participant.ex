defmodule TableTime.Scheduling.Participant do
  @moduledoc """
  A user who is going to a session: a real commitment, made with the Join
  button or in the web UI. Leaving deletes it. Counts toward capacity.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  postgres do
    table "participants"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
      reference :session, on_delete: :delete
      reference :user, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :join do
      description "Adds the actor; doing it again changes nothing."
      accept [:session_id]
      transaction? true
      upsert? true
      upsert_identity :unique_session_user
      upsert_fields [:updated_at]

      change relate_actor(:user)
      change TableTime.Scheduling.Changes.EnsureRoom
      change TableTime.Scheduling.Changes.RequestSessionSync
    end

    destroy :leave do
      require_atomic? false
      change TableTime.Scheduling.Changes.RequestSessionSync
    end
  end

  policies do
    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action(:leave) do
      authorize_if expr(user_id == ^actor(:id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end
  end

  # Every successful action broadcasts an `%Ash.Notifier.Notification{}` on
  # "guild:<guild_id>:sessions" (see `TableTime.Scheduling.topic/2`), after the
  # transaction commits. LiveViews subscribe to it to refresh.
  pub_sub do
    module Phoenix.PubSub
    name TableTime.PubSub
    prefix "guild"

    publish_all :create, [:guild_id, "sessions"]
    publish_all :update, [:guild_id, "sessions"]
    publish_all :destroy, [:guild_id, "sessions"]
  end

  multitenancy do
    strategy :attribute
    attribute :guild_id
  end

  attributes do
    uuid_v7_primary_key :id
    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :session, TableTime.Scheduling.Session do
      allow_nil? false
      public? true
    end

    belongs_to :user, TableTime.Accounts.User do
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :unique_session_user, [:session_id, :user_id]
  end
end

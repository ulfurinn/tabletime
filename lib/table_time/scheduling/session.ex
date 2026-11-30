defmodule TableTime.Scheduling.Session do
  @moduledoc """
  An evening of games in one guild: a host, a venue, a start and an end. It's
  the source of truth the Discord event and the calendar feeds are copied
  from.

  Times are stored in UTC together with the IANA time zone they were booked
  in. Forms work in wall-clock time (`starts_at_local` / `ends_at_local`).
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshStateMachine]

  alias TableTime.Scheduling.Changes

  postgres do
    table "sessions"
    repo TableTime.Repo

    custom_indexes do
      index [:guild_id, :starts_at]
    end

    references do
      reference :guild, on_delete: :delete
      reference :venue, on_delete: :restrict
      reference :host, on_delete: :restrict
    end
  end

  # The session's lifecycle. Actions request a state with
  # `transition_state/1`, and AshStateMachine refuses transitions that aren't
  # listed here.
  state_machine do
    state_attribute :status
    initial_states [:scheduled]
    default_initial_state :scheduled

    transitions do
      transition :cancel, from: :scheduled, to: :cancelled
      transition :complete, from: :scheduled, to: :completed
    end
  end

  actions do
    defaults [:read]

    read :upcoming do
      description "Scheduled sessions that haven't ended yet, soonest first."
      filter expr(status == :scheduled and ends_at > now())
      prepare build(sort: [starts_at: :asc])
    end

    create :create do
      primary? true
      accept [:title, :description, :capacity, :planned_games, :timezone]

      argument :venue_id, :uuid, allow_nil?: false
      argument :starts_at_local, :naive_datetime, allow_nil?: false
      argument :ends_at_local, :naive_datetime, allow_nil?: false

      change relate_actor(:host)
      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      change Changes.DefaultTimezone
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      change Changes.SetTimesFromLocal

      validate compare(:starts_at, greater_than: &DateTime.utc_now/0),
        message: "must be in the future"

      validate compare(:ends_at, greater_than: :starts_at), message: "must be after the start"
    end

    update :update do
      primary? true
      require_atomic? false
      accept [:title, :description, :capacity, :planned_games, :timezone]

      argument :venue_id, :uuid
      argument :starts_at_local, :naive_datetime
      argument :ends_at_local, :naive_datetime

      validate attribute_equals(:status, :scheduled),
        message: "only scheduled sessions can be changed"

      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      change Changes.SetTimesFromLocal

      validate compare(:starts_at, greater_than: &DateTime.utc_now/0),
        message: "must be in the future",
        where: [changing(:starts_at)]

      validate compare(:ends_at, greater_than: :starts_at), message: "must be after the start"
      change Changes.FlagLateChange
      change set_attribute(:needs_discord_sync?, true)
    end

    update :cancel do
      require_atomic? false
      change transition_state(:cancelled)
      change {Changes.FlagLateChange, cancel?: true}
      change set_attribute(:needs_discord_sync?, true)
    end

    update :complete do
      change transition_state(:completed)
      change set_attribute(:late_change?, false)
      change set_attribute(:needs_discord_sync?, true)
    end

    update :reassign_venue do
      description "Moves the session to another venue when venues are merged."
      accept [:venue_id]
      change set_attribute(:needs_discord_sync?, true)
    end

    update :request_sync do
      description "Marks the session for a Discord sync after its participants or interest change."
      change set_attribute(:needs_discord_sync?, true)
    end

    update :mark_synced do
      description "Records the Discord copies after a sync (ULF-52)."
      accept [:discord_event_id, :discord_message_id]
      change set_attribute(:needs_discord_sync?, false)
    end
  end

  # Policies are checked on every action called with `authorize?: true` (the
  # default). Each `policy` applies when its condition matches, and all
  # applicable policies must pass. The internal actions are forbidden
  # outright, so only internal callers (`authorize?: false`) can run them.
  policies do
    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action([:update, :cancel]) do
      authorize_if expr(host_id == ^actor(:id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([:complete, :reassign_venue, :request_sync, :mark_synced]) do
      forbid_if always()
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

    attribute :title, :string do
      allow_nil? false
      public? true
      constraints trim?: true, min_length: 1, max_length: 100
    end

    attribute :description, :string do
      public? true
    end

    attribute :starts_at, :utc_datetime do
      allow_nil? false
      public? true
    end

    attribute :ends_at, :utc_datetime do
      allow_nil? false
      public? true
    end

    attribute :timezone, :string do
      description "The IANA time zone the session was booked in."
      allow_nil? false
      public? true
    end

    attribute :capacity, :integer do
      description "How many can join; no limit when empty."
      public? true
      constraints min: 1
    end

    attribute :planned_games, {:array, :string} do
      allow_nil? false
      default []
      public? true
    end

    attribute :late_change?, :boolean do
      description "Whether the last change was a late one; see `Changes.FlagLateChange`."
      allow_nil? false
      default false
      public? true
    end

    attribute :needs_discord_sync?, :boolean do
      description "Set by every change; the Discord sync (ULF-52) clears it."
      allow_nil? false
      default true
      public? true
    end

    attribute :discord_event_id, :integer do
      public? true
    end

    attribute :discord_message_id, :integer do
      public? true
    end

    attribute :series_id, :uuid do
      description "The recurring series this occurrence belongs to (ULF-58)."
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :host, TableTime.Accounts.User do
      allow_nil? false
      public? true
    end

    belongs_to :venue, TableTime.Scheduling.Venue do
      allow_nil? false
      public? true
    end

    has_many :participants, TableTime.Scheduling.Participant do
      public? true
    end

    has_many :interests, TableTime.Scheduling.Interest do
      public? true
    end
  end

  calculations do
    calculate :going?, :boolean, expr(exists(participants, user_id == ^actor(:id))) do
      description "Whether the actor is going."
      public? true
    end

    calculate :interested?, :boolean, expr(exists(interests, user_id == ^actor(:id))) do
      description "Whether the actor is interested."
      public? true
    end
  end

  aggregates do
    count :going_count, :participants do
      public? true
    end

    count :interested_count, :interests do
      public? true
    end
  end
end

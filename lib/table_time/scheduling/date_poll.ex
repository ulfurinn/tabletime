defmodule TableTime.Scheduling.DatePoll do
  @moduledoc """
  A vote on which day a session falls. Members vote for any of its options
  (`DatePollOption`), one or more each; the poll is then decided on one of
  them, or cancelled.

  A session has at most one open poll at a time.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshStateMachine]

  alias TableTime.Scheduling.{Changes, Validations}

  postgres do
    table "date_polls"
    repo TableTime.Repo

    # An identity with a `where` becomes a partial unique index. Ash can't
    # turn the expression into SQL by itself, so it's given here.
    identity_wheres_to_sql unique_open_poll: "status = 'open'"

    references do
      reference :guild, on_delete: :delete
      reference :session, on_delete: :delete
    end
  end

  # `:*` stands for any update action. Deciding and cancelling come with
  # their own actions later; the states they lead to are declared now.
  state_machine do
    state_attribute :status
    initial_states [:open]
    default_initial_state :open

    transitions do
      transition :*, from: :open, to: [:decided, :cancelled]
    end
  end

  actions do
    defaults [:read]

    read :open_for_session do
      description "The session's open poll, with its days in order, whether each has started, and their vote counts."
      argument :session_id, :uuid, allow_nil?: false
      get? true
      filter expr(session_id == ^arg(:session_id) and status == :open)
      prepare build(load: [options: [:starts_at, :ends_at, :started?, :vote_count]])
    end

    create :open do
      description "Opens a poll on a scheduled session's day, with `dates` as its options."
      accept [:session_id, :closes_at]
      argument :dates, {:array, :date}, allow_nil?: false
      transaction? true

      change Changes.DefaultPollDeadline
      validate Validations.PollDates
      change Changes.CreatePollOptions
      change Changes.MarkDayPending
    end

    update :request_sync do
      description "Marks the poll for a Discord sync after a vote."
      change atomic_update(:sync_version, expr(sync_version + 1))
    end
  end

  policies do
    # AshOban's own jobs.
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    # Whoever may edit the session runs its poll.
    policy action(:open) do
      authorize_if TableTime.Scheduling.Checks.CanEditSession
    end

    policy action(:request_sync) do
      forbid_if always()
    end
  end

  # Broadcast on "guild:<guild_id>:sessions", like the session itself, so
  # LiveViews showing the session refresh.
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

    attribute :closes_at, :utc_datetime do
      description "When the poll is decided by its votes, if nobody decides it before."
      allow_nil? false
      public? true
    end

    attribute :decided_option_id, :uuid do
      description "The day the poll was decided on."
      public? true
    end

    attribute :discord_message_id, :integer do
      public? true
    end

    attribute :discord_channel_id, :integer do
      description "The channel the poll message is in."
      public? true
    end

    # Like the session's: see `Session`.
    attribute :sync_version, :integer do
      description "Incremented by every change that Discord should show."
      allow_nil? false
      default 1
    end

    attribute :discord_synced_version, :integer do
      description "The `sync_version` Discord shows; 0 before the first sync."
      allow_nil? false
      default 0
    end

    attribute :announced?, :boolean do
      description "Whether the decision has been announced on Discord."
      allow_nil? false
      default false
    end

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

    has_many :options, TableTime.Scheduling.DatePollOption do
      destination_attribute :poll_id
      sort date: :asc
      public? true
    end
  end

  identities do
    identity :unique_open_poll, [:session_id],
      where: expr(status == :open),
      message: "already has an open poll"
  end
end

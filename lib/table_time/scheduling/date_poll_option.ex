defmodule TableTime.Scheduling.DatePollOption do
  @moduledoc """
  One candidate day of a `DatePoll`: a date in the session's time zone. The
  session keeps its time of day and length on whichever day wins.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  alias TableTime.Scheduling.Calculations.OptionTimes

  postgres do
    table "date_poll_options"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
      reference :poll, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :create do
      description "Adds a day to a poll being opened; see `Changes.CreatePollOptions`."
      accept [:poll_id, :date]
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

    policy action(:create) do
      forbid_if always()
    end
  end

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

    attribute :date, :date do
      allow_nil? false
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :poll, TableTime.Scheduling.DatePoll do
      allow_nil? false
      public? true
    end

    has_many :votes, TableTime.Scheduling.DatePollVote do
      destination_attribute :option_id
      public? true
    end
  end

  calculations do
    calculate :starts_at, :utc_datetime, {OptionTimes, field: :starts_at} do
      public? true
    end

    calculate :ends_at, :utc_datetime, {OptionTimes, field: :ends_at} do
      public? true
    end

    calculate :started?, :boolean, {OptionTimes, field: :started?} do
      description "Whether the day has started, so that it can't be voted for or win any more."
      public? true
    end
  end

  aggregates do
    count :vote_count, :votes do
      public? true
    end
  end

  identities do
    identity :unique_poll_date, [:poll_id, :date]
  end
end

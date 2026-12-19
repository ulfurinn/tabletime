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
    extensions: [AshStateMachine, AshOban]

  alias TableTime.Discord.InterestSync
  alias TableTime.Discord.JobResult
  alias TableTime.Discord.Nudge
  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling.Changes

  # See `TableTime.Feeds`.
  @cancelled_kept_for_hours Application.compile_env(
                              :table_time,
                              [TableTime.Feeds, :cancelled_kept_for_hours],
                              48
                            )
  alias TableTime.Scheduling.Validations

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
      reference :series, on_delete: :nilify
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

  # AshOban triggers: for every record matching `where`, a job runs `action`.
  # The scheduler looks for them on the cron's schedule, across all guilds
  # (its read action doesn't need a tenant), and each job then runs in its
  # own record's guild.
  oban do
    use_tenant_from_record? true

    triggers do
      # Runs on the bot node, where the `discord` queue is.
      trigger :sync_discord do
        action :sync_to_discord
        read_action :for_triggers
        queue :discord
        scheduler_queue :discord
        scheduler_cron "* * * * *"
        max_attempts 5
        worker_module_name __MODULE__.SyncDiscord.Worker
        scheduler_module_name __MODULE__.SyncDiscord.Scheduler

        where expr(
                needs_discord_sync? and discord_visible? and guild.active? and
                  not is_nil(guild.booking_channel_id) and
                  (ends_at > now() or not is_nil(discord_message_id))
              )
      end

      # Only run by `TableTime.Discord.InterestSync`. A run that has started
      # may have missed a change, so it doesn't stand in the way of another.
      trigger :reconcile_interest do
        action :reconcile_interest
        read_action :for_triggers
        queue :discord
        scheduler_cron false
        max_attempts 5
        worker_opts unique: [period: :infinity, states: [:available, :scheduled, :retryable]]
        worker_module_name __MODULE__.ReconcileInterest.Worker
        scheduler_module_name __MODULE__.ReconcileInterest.Scheduler
        where expr(status == :scheduled and not is_nil(discord_event_id))
      end

      # Asks the channel for a host a few days before a series' night that
      # has none; once.
      trigger :nudge do
        action :nudge
        read_action :for_triggers
        queue :discord
        scheduler_queue :discord
        scheduler_cron "*/15 * * * *"
        max_attempts 5
        worker_module_name __MODULE__.Nudge.Worker
        scheduler_module_name __MODULE__.Nudge.Scheduler

        where expr(
                status == :scheduled and not is_nil(series_id) and series.status == :active and
                  is_nil(host_id) and is_nil(nudged_at) and starts_at > now() and
                  starts_at < datetime_add(now(), guild.nudge_days_before, :day) and
                  inserted_at < ago(24, :hour) and guild.active? and
                  not is_nil(guild.booking_channel_id)
              )
      end

      trigger :complete do
        action :complete
        read_action :for_triggers
        queue :default
        scheduler_queue :default
        scheduler_cron "*/5 * * * *"
        worker_module_name __MODULE__.Complete.Worker
        scheduler_module_name __MODULE__.Complete.Scheduler
        where expr(status == :scheduled and ends_at <= now())
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Sessions of every guild, for AshOban's schedulers."
      multitenancy :allow_global
      pagination keyset?: true, required?: false
    end

    # Generic actions rather than updates: they call Discord, so they must run
    # without holding a transaction or a lock on the row.
    action :sync_to_discord do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> SessionSync.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    action :reconcile_interest do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> InterestSync.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    action :nudge do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> Nudge.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    read :scheduled_for_event do
      description "The scheduled session with this Discord event, if it's a session's."
      argument :discord_event_id, :integer, allow_nil?: false
      get? true
      filter expr(discord_event_id == ^arg(:discord_event_id) and status == :scheduled)
    end

    read :upcoming do
      description "Scheduled sessions that haven't ended yet, soonest first."
      filter expr(status == :scheduled and ends_at > now())
      prepare build(sort: [starts_at: :asc])
    end

    read :upcoming_in_series do
      description "A series' scheduled nights that haven't ended yet, soonest first."
      argument :series_id, :uuid, allow_nil?: false
      filter expr(series_id == ^arg(:series_id) and status == :scheduled and ends_at > now())
      prepare build(sort: [starts_at: :asc])
    end

    read :calendar do
      description "Sessions that belong in the calendar feeds, whatever their status."
      filter expr(in_feeds?)
      prepare build(sort: [starts_at: :asc, id: :asc])
    end

    read :my_calendar do
      description "Of those, the ones the actor hosts or goes to, and is interested in if asked."
      argument :interested?, :boolean, allow_nil?: false, default: false

      filter expr(
               in_feeds? and
                 (host_id == ^actor(:id) or going? or (^arg(:interested?) and interested?))
             )

      prepare build(sort: [starts_at: :asc, id: :asc])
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
      validate Validations.SessionTimes
      change Changes.SetAnnouncedBaseline
      change run_oban_trigger(:sync_discord)
    end

    create :create_undecided do
      description """
      Books a session whose day is still to be voted on. It takes the times of
      the earliest of `dates` for now, and a poll on all of them is opened in
      the same transaction.
      """

      accept [:title, :description, :capacity, :timezone]

      argument :venue_id, :uuid, allow_nil?: false
      argument :dates, {:array, :date}, allow_nil?: false
      argument :start_time, :time, allow_nil?: false
      argument :end_time, :time, allow_nil?: false
      argument :closes_at, :utc_datetime
      # Computed from the above; see `Changes.SetTimesFromDates`.
      argument :starts_at_local, :naive_datetime
      argument :ends_at_local, :naive_datetime

      change relate_actor(:host)
      change set_attribute(:tentative?, true)
      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      change Changes.DefaultTimezone
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      change Changes.SetTimesFromDates
      change Changes.SetTimesFromLocal
      validate Validations.SessionTimes
      change Changes.SetAnnouncedBaseline
      change Changes.OpenPollOnDay
    end

    create :create_occurrence do
      description "Books one night of a series; see `Series.Materialise`."

      accept [
        :title,
        :description,
        :capacity,
        :planned_games,
        :timezone,
        :host_id,
        :series_id,
        :occurrence_date
      ]

      argument :venue_id, :uuid, allow_nil?: false
      argument :starts_at_local, :naive_datetime, allow_nil?: false
      argument :ends_at_local, :naive_datetime, allow_nil?: false

      # Two runs may book the same night at once. The second one then
      # changes nothing about the row the first one wrote: the unique
      # identity turns the insert into a no-op update, and a cancelled night
      # stays cancelled.
      upsert? true
      upsert_identity :unique_occurrence
      upsert_fields []

      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      change Changes.SetTimesFromLocal
      validate Validations.SessionTimes
      change Changes.SetAnnouncedBaseline
      change run_oban_trigger(:sync_discord)
    end

    create :adopt do
      description """
      Takes over an event someone made on Discord by hand; see
      `TableTime.Discord.Adoption`. Its fields are the event's, which is also
      what the two sides agree on so far.
      """

      accept [
        :title,
        :description,
        :host_id,
        :starts_at,
        :ends_at,
        :discord_event_id,
        :discord_event_name,
        :discord_event_description,
        :discord_event_location,
        :discord_event_starts_at,
        :discord_event_ends_at,
        :discord_message_id,
        :discord_channel_id
      ]

      argument :venue_id, :uuid, allow_nil?: false

      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      change Changes.DefaultTimezone
      validate Validations.SessionTimes
      change Changes.SetAnnouncedBaseline
      change run_oban_trigger(:sync_discord)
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
      validate Validations.SessionTimes
      validate Validations.NotWhileDayPending
      change Changes.GiveDay
      change Changes.DetachOccurrence
      change Changes.FlagLateChange
      change {Changes.BumpCalendarVersion, when_shown?: true}
      change Changes.BumpSyncVersion
      change Changes.RequestPollSync
    end

    # `update` for an edit made to the session's event on Discord: the same
    # checks and consequences, with times already in UTC. Internal: Discord
    # doesn't say who made the edit, so there's no actor, and a late one is
    # announced to the host too.
    update :pull_from_discord do
      require_atomic? false
      accept [:title, :description, :starts_at, :ends_at]

      argument :venue_id, :uuid

      validate attribute_equals(:status, :scheduled),
        message: "only scheduled sessions can be changed"

      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      validate Validations.SessionTimes
      validate Validations.NotWhileDayPending
      change Changes.DetachOccurrence
      change Changes.FlagLateChange
      change {Changes.BumpCalendarVersion, when_shown?: true}
      change Changes.BumpSyncVersion
      change Changes.RequestPollSync
    end

    # `update` for edits to a whole series: the same, except that the night
    # stays attached and its host can change. Keep the two in step.
    update :update_from_series do
      description "Applies a series edit to one of its nights; see `Series.Propagation`."
      require_atomic? false
      accept [:title, :description, :capacity, :planned_games, :timezone, :host_id]

      argument :venue_id, :uuid
      argument :starts_at_local, :naive_datetime
      argument :ends_at_local, :naive_datetime

      validate attribute_equals(:status, :scheduled),
        message: "only scheduled sessions can be changed"

      change manage_relationship(:venue_id, :venue, type: :append_and_remove)
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      change Changes.SetTimesFromLocal
      validate Validations.SessionTimes
      change Changes.FlagLateChange
      change {Changes.BumpCalendarVersion, when_shown?: true}
      change Changes.BumpSyncVersion
      change Changes.RequestPollSync
    end

    destroy :remove_occurrence do
      description "Removes a series' night that nobody will miss; see `Series.Propagation.empty?/1`."
    end

    update :claim_host do
      description "Makes the actor the host of a night nobody hosts yet."
      require_atomic? false

      # Part of the UPDATE's WHERE: if someone else claimed the night since it
      # was read, nothing is updated and the action fails as stale.
      change filter(expr(is_nil(host_id) and status == :scheduled and ends_at > now()))
      change relate_actor(:host)
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
    end

    update :cancel do
      require_atomic? false
      change transition_state(:cancelled)
      change set_attribute(:cancelled_at, &DateTime.utc_now/0)
      change {Changes.FlagLateChange, cancel?: true}
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
      change Changes.CancelOpenPoll
    end

    update :complete do
      require_atomic? false
      change transition_state(:completed)
      change set_attribute(:late_change?, false)
      change Changes.BumpSyncVersion
      change Changes.CancelOpenPoll
    end

    update :reassign_venue do
      description "Moves the session to another venue when venues are merged."
      accept [:venue_id]
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
    end

    update :touch_calendar do
      description "Counts a change of the session's venue, which calendars show."
      change Changes.BumpCalendarVersion
    end

    update :request_sync do
      description "Marks the session for a Discord sync after something it shows changes elsewhere."
      change Changes.BumpSyncVersion
    end

    update :poll_opened do
      description """
      Counts a poll opening on the session's day, which calendars and Discord
      show. A series' night is detached, like by any edit of the one night.
      """

      change atomic_update(:detached?, expr(detached? or not is_nil(series_id)))
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
    end

    update :move_to_day do
      description """
      Moves the session to the day its poll was decided on, keeping its time of
      day; see `Changes.DecidePoll`. Not a late change: the decision is
      announced on its own, so the new times are what people are told.
      """

      require_atomic? false
      argument :starts_at_local, :naive_datetime, allow_nil?: false
      argument :ends_at_local, :naive_datetime, allow_nil?: false

      validate attribute_equals(:status, :scheduled),
        message: "only scheduled sessions can be moved"

      change set_attribute(:tentative?, false)
      change Changes.SetTimesFromLocal
      validate Validations.SessionTimes
      change {Changes.SetAnnouncedBaseline, times_only?: true}
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
    end

    update :poll_closed do
      description "Counts a poll on the session's day closing without moving it, which calendars and Discord show."
      change Changes.BumpCalendarVersion
      change Changes.BumpSyncVersion
    end

    update :record_discord_ids do
      description "Keeps the IDs of the Discord copies as soon as they exist, so that a retry updates them."

      accept [
        :discord_event_id,
        :discord_event_starts_at,
        :discord_message_id,
        :discord_channel_id
      ]
    end

    update :forget_event do
      description "Drops the link to an event that's over or gone, with what it looked like."
      change set_attribute(:discord_event_id, nil)
      change set_attribute(:discord_event_starts_at, nil)
      change set_attribute(:discord_event_name, nil)
      change set_attribute(:discord_event_description, nil)
      change set_attribute(:discord_event_location, nil)
      change set_attribute(:discord_event_ends_at, nil)
    end

    update :record_event_baseline do
      description "Keeps what the Discord event looks like now that the two sides agree."

      accept [
        :discord_event_name,
        :discord_event_description,
        :discord_event_location,
        :discord_event_starts_at,
        :discord_event_ends_at
      ]
    end

    update :mark_nudged do
      description "Records that the channel was asked to find a host."
      change set_attribute(:nudged_at, &DateTime.utc_now/0)
    end

    update :mark_synced do
      description "Records that Discord shows the session as it was at `version`."
      argument :version, :integer, allow_nil?: false
      change set_attribute(:discord_synced_version, arg(:version))
    end

    update :mark_announced do
      description """
      Records what people on Discord have been told, as of `version`. A late
      change made after that version stays pending.
      """

      argument :version, :integer, allow_nil?: false
      argument :starts_at, :utc_datetime, allow_nil?: false
      argument :ends_at, :utc_datetime, allow_nil?: false
      argument :venue_id, :uuid, allow_nil?: false
      argument :status, :atom, allow_nil?: false

      change set_attribute(:announced_starts_at, arg(:starts_at))
      change set_attribute(:announced_ends_at, arg(:ends_at))
      change set_attribute(:announced_venue_id, arg(:venue_id))
      change set_attribute(:announced_status, arg(:status))

      change atomic_update(
               :late_announcement_pending?,
               expr(late_announcement_pending? and sync_version > ^arg(:version))
             )

      change atomic_update(
               :late_announcement_to_host?,
               expr(late_announcement_to_host? and sync_version > ^arg(:version))
             )
    end
  end

  # Policies are checked on every action called with `authorize?: true` (the
  # default). Each `policy` applies when its condition matches, and all
  # applicable policies must pass. The internal actions are forbidden
  # outright, so only internal callers (`authorize?: false`) can run them.
  policies do
    # AshOban's own jobs.
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action([:update, :cancel]) do
      authorize_if expr(host_id == ^actor(:id))
      # A night nobody hosts is looked after by whoever runs its series.
      authorize_if expr(is_nil(host_id) and series.owner_id == ^actor(:id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([
             :create_occurrence,
             :update_from_series,
             :remove_occurrence,
             :mark_nudged,
             :complete,
             :reassign_venue,
             :touch_calendar,
             :request_sync,
             :poll_opened,
             :move_to_day,
             :poll_closed,
             :record_discord_ids,
             :record_event_baseline,
             :forget_event,
             :pull_from_discord,
             :adopt,
             :mark_synced,
             :mark_announced
           ]) do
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
      # What the Discord form has room for.
      constraints min: 1, max: 10_000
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

    attribute :late_announcement_pending?, :boolean do
      description "Whether a late change still has to be announced on Discord. Later edits don't clear it."
      allow_nil? false
      default false
    end

    attribute :late_announcement_to_host?, :boolean do
      description "Whether someone other than the host made a late change that's still to be announced."
      allow_nil? false
      default false
    end

    # What people on Discord were last told, to announce what changed since.
    attribute :announced_starts_at, :utc_datetime, allow_nil?: false
    attribute :announced_ends_at, :utc_datetime, allow_nil?: false
    attribute :announced_venue_id, :uuid, allow_nil?: false

    attribute :announced_status, :atom do
      allow_nil? false
      default :scheduled
      constraints one_of: [:scheduled, :cancelled, :completed]
    end

    # Counted rather than a flag: a change made while a sync is running leaves
    # the two versions apart, so it isn't lost. `atomic_update` in the actions
    # makes the increment part of the SQL UPDATE, so concurrent changes can't
    # overwrite each other's count either.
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

    attribute :discord_event_id, :integer do
      public? true
    end

    attribute :discord_event_starts_at, :utc_datetime do
      description "The start the Discord event has. Once that has passed, Discord won't move it."
    end

    # The event as Discord last had it when the two sides agreed, with
    # `discord_event_starts_at`: an edit made on Discord since shows as a
    # difference from these. No name means no baseline (older sessions).
    attribute :discord_event_name, :string
    attribute :discord_event_description, :string
    attribute :discord_event_location, :string
    attribute :discord_event_ends_at, :utc_datetime

    attribute :discord_message_id, :integer do
      public? true
    end

    attribute :discord_channel_id, :integer do
      description "The channel the session message is in."
      public? true
    end

    attribute :calendar_sequence, :integer do
      description "Incremented by every change that calendar feeds show: their `SEQUENCE`."
      allow_nil? false
      default 0
    end

    # Not `updated_at`, which Discord syncs and joins touch too.
    attribute :calendar_changed_at, :utc_datetime do
      description "When `calendar_sequence` last changed."
      allow_nil? false
      default &DateTime.utc_now/0
    end

    # Not `calendar_changed_at`: a venue change still bumps that afterwards.
    attribute :cancelled_at, :utc_datetime do
      description "When the session was cancelled."
      public? true
    end

    attribute :occurrence_date, :date do
      description "The date of the series' night this is, in the series' time zone."
      public? true
    end

    attribute :detached?, :boolean do
      description "Whether this night was changed on its own, so series edits leave it alone."
      allow_nil? false
      default false
      public? true
    end

    attribute :tentative?, :boolean do
      description "Whether the session was booked without a day, which a poll is to decide."
      allow_nil? false
      default false
      public? true
    end

    attribute :nudged_at, :utc_datetime do
      description "When the channel was asked to find a host for this night."
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :host, TableTime.Accounts.User do
      description "Who hosts the night. One-off sessions always have one; a series' night may be waiting for a volunteer."
      public? true
    end

    belongs_to :venue, TableTime.Scheduling.Venue do
      allow_nil? false
      public? true
    end

    belongs_to :series, TableTime.Scheduling.Series do
      description "The recurring series this night belongs to, if any."
      public? true
    end

    # Not stored anywhere: a relationship can be defined by a filter alone.
    # `parent/1` refers to the session the relationship is read from.
    has_many :earlier_upcoming_siblings, __MODULE__ do
      description "The scheduled nights of the same series that start before this one and haven't ended."
      no_attributes? true

      filter expr(
               not is_nil(parent(series_id)) and series_id == parent(series_id) and
                 status == :scheduled and ends_at > now() and starts_at < parent(starts_at)
             )
    end

    has_many :participants, TableTime.Scheduling.Participant do
      public? true
    end

    has_many :interests, TableTime.Scheduling.Interest do
      public? true
    end

    has_many :date_polls, TableTime.Scheduling.DatePoll do
      public? true
    end

    # A relationship can carry a filter of its own: this one is the polls
    # relationship narrowed to the poll that's still open, if there is one.
    has_one :open_poll, TableTime.Scheduling.DatePoll do
      filter expr(status == :open)
      public? true
    end
  end

  calculations do
    calculate :needs_discord_sync?, :boolean, expr(sync_version > discord_synced_version) do
      description "Whether Discord is behind."
    end

    calculate :discord_visible?,
              :boolean,
              expr(
                (is_nil(series_id) or not is_nil(discord_event_id) or
                   not is_nil(discord_message_id) or
                   earlier_upcoming_siblings_count < guild.series_discord_lookahead) and
                  not tentative?
              ) do
      description """
      Whether the session belongs on Discord: one-off sessions always do, and
      a series' nights once they're among its next few. A night that's been
      posted stays, so that it keeps up with changes. A tentative session,
      whose day isn't known, doesn't.
      """
    end

    calculate :in_feeds?,
              :boolean,
              expr(
                not tentative? and ends_at > ago(30, :day) and
                  (is_nil(cancelled_at) or cancelled_at > ago(@cancelled_kept_for_hours, :hour))
              ) do
      description """
      Whether the session is recent enough for the calendar feeds, and has a
      day: a tentative session, whose day is still to be decided, stays out.
      """
    end

    calculate :going?, :boolean, expr(exists(participants, user_id == ^actor(:id))) do
      description "Whether the actor is going."
      public? true
    end

    calculate :interested?, :boolean, expr(exists(interests, user_id == ^actor(:id))) do
      description "Whether the actor is interested."
      public? true
    end

    # `exists/1` on a relationship takes its filter along: here, `open_poll`'s.
    calculate :day_pending?, :boolean, expr(exists(open_poll)) do
      description "Whether a poll on the session's day is open."
      public? true
    end
  end

  aggregates do
    count :earlier_upcoming_siblings_count, :earlier_upcoming_siblings do
      # The Discord sync trigger filters on this in a read across all guilds,
      # where Ash otherwise requires a tenant for the aggregate. The siblings
      # are the same series' nights, so they're in the same guild anyway.
      multitenancy :bypass
    end

    count :going_count, :participants do
      public? true
    end

    count :interested_count, :interests do
      public? true
    end
  end

  # One session per night of a series, whatever its status, so a cancelled
  # night is never booked again. One-off sessions have no series, and nulls
  # never clash in a unique index.
  identities do
    identity :unique_occurrence, [:series_id, :occurrence_date]

    # One session per event, so taking an event over twice makes one.
    identity :unique_discord_event, [:discord_event_id]
  end
end

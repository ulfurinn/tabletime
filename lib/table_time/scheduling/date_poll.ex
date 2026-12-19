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
    extensions: [AshStateMachine, AshOban]

  require Ash.Query
  require Logger

  alias TableTime.Discord.JobResult
  alias TableTime.Discord.PollSync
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
      reference :decided_by, on_delete: :nilify
    end
  end

  # Deciding cancels the poll instead when no day is left that hasn't started.
  state_machine do
    state_attribute :status
    initial_states [:open]
    default_initial_state :open

    transitions do
      transition :decide, from: :open, to: [:decided, :cancelled]
      transition :cancel, from: :open, to: :cancelled
      transition :abandon, from: :open, to: :cancelled
    end
  end

  # Like `Session`'s triggers: see there.
  oban do
    use_tenant_from_record? true

    triggers do
      trigger :close do
        action :close
        read_action :for_triggers
        queue :default
        scheduler_queue :default
        scheduler_cron "* * * * *"
        # A decision that keeps failing would otherwise be tried again every
        # minute for ever: after the last attempt, `on_error` cancels the poll,
        # which takes it out of the trigger's `where`.
        max_attempts 3
        on_error :abandon
        worker_module_name __MODULE__.Close.Worker
        scheduler_module_name __MODULE__.Close.Scheduler
        where expr(status == :open and closes_at <= now())
      end

      # Like the session's: runs on the bot node, where the `discord` queue is.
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
                sync_version > discord_synced_version and guild.active? and
                  not is_nil(guild.booking_channel_id)
              )
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Polls of every guild, for AshOban's schedulers."
      multitenancy :allow_global
      pagination keyset?: true, required?: false
    end

    # The job doesn't check the trigger's `where` again, so `close/2` does.
    action :close do
      description "Decides the poll by its votes once its deadline has passed."
      argument :primary_key, :map, allow_nil?: false
      run fn input, _context -> close(input.arguments.primary_key["id"], input.tenant) end
    end

    # Calls Discord, so it runs without holding a transaction or a lock; see
    # `Session :sync_to_discord`.
    action :sync_to_discord do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> PollSync.run(input.tenant)
        |> JobResult.to_action()
      end
    end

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
      change run_oban_trigger(:sync_discord)
    end

    update :decide do
      description """
      Decides the poll on `option_id`'s day, or without one on the day with the
      most votes; see `Changes.DecidePoll`.
      """

      argument :option_id, :uuid
      require_atomic? false

      # Part of the UPDATE's WHERE: if the poll was decided or cancelled since
      # it was read, nothing is updated and the action fails as stale.
      change filter(expr(status == :open))
      # Reads the poll again, locked until the transaction ends, before the
      # hooks below run on it.
      change get_and_lock_for_update()
      # `relate_actor` sets `decided_by` to the actor; with no actor, the
      # deadline job, it stays nil.
      change relate_actor(:decided_by, allow_nil?: true)
      change Changes.DecidePoll
      change Changes.BumpSyncVersion
      change Changes.MarkDaySettled
    end

    update :cancel do
      description "Closes the poll without deciding; the session stays on its day."
      require_atomic? false

      change filter(expr(status == :open))
      validate Validations.PollCancellable
      change transition_state(:cancelled)
      change Changes.BumpSyncVersion
      change Changes.MarkDaySettled
    end

    update :abandon do
      description "Cancels a poll the deadline couldn't decide; the `:close` trigger's `on_error`."
      require_atomic? false
      # AshOban passes the last attempt's error.
      argument :error, :term

      change filter(expr(status == :open))
      change transition_state(:cancelled)
      change Changes.BumpSyncVersion
      change Changes.MarkDaySettled

      change after_action(fn changeset, poll, _context ->
               error = Ash.Changeset.get_argument(changeset, :error)
               reason = if is_exception(error), do: Exception.message(error), else: inspect(error)

               Logger.warning(
                 "Cancelled date poll #{poll.id}: it couldn't be decided at its deadline: " <>
                   reason
               )

               {:ok, poll}
             end)
    end

    update :request_sync do
      description "Marks the poll for a Discord sync after a vote."
      change Changes.BumpSyncVersion
    end

    update :record_discord_ids do
      description "Keeps the IDs of the poll message as soon as it exists, so that a retry edits it."
      accept [:discord_message_id, :discord_channel_id]
    end

    update :mark_announced do
      description "Records that the decision has been announced on Discord."
      change set_attribute(:announced?, true)
    end

    update :mark_synced do
      description "Records that Discord shows the poll as it was at `version`."
      argument :version, :integer, allow_nil?: false
      change set_attribute(:discord_synced_version, arg(:version))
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
    policy action([:open, :decide, :cancel]) do
      authorize_if TableTime.Scheduling.Checks.CanEditSession
    end

    policy action([
             :close,
             :abandon,
             :request_sync,
             :sync_to_discord,
             :record_discord_ids,
             :mark_announced,
             :mark_synced
           ]) do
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

    # Defines `decided_option_id` too. The option belongs to this poll in
    # turn: a pair of references that point at each other.
    belongs_to :decided_option, TableTime.Scheduling.DatePollOption do
      description "The day the poll was decided on."
      public? true
    end

    belongs_to :decided_by, TableTime.Accounts.User do
      description "Who decided the poll; nobody if the deadline did."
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

  @doc false
  # `:close`: decides the poll, unless it's no longer open or its deadline
  # hasn't come. A decision made meanwhile is just as good.
  def close(id, tenant) do
    opts = [tenant: tenant, authorize?: false]
    now = DateTime.utc_now()

    __MODULE__
    |> Ash.Query.filter(id == ^id and status == :open and closes_at <= ^now)
    |> Ash.read_one(opts)
    |> case do
      {:ok, nil} ->
        :ok

      {:ok, poll} ->
        case Ash.update(poll, %{}, [action: :decide] ++ opts) do
          {:ok, _} -> :ok
          {:error, error} -> if stale?(error), do: :ok, else: {:error, error}
        end

      error ->
        error
    end
  end

  defp stale?(%Ash.Error.Invalid{errors: errors}),
    do: Enum.any?(errors, &match?(%Ash.Error.Changes.StaleRecord{}, &1))

  defp stale?(_error), do: false
end

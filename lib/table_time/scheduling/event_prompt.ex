defmodule TableTime.Scheduling.EventPrompt do
  @moduledoc """
  A scheduled event someone made on Discord by hand, and the bot's question
  about it in the booking channel: shall I manage it as a session?

  Every event the bot hears of that isn't a session's gets one, once.
  `waiting` means it's known but can't be a session as it is (a voice event,
  say); an edit can make it `open`, which is when it's asked about. Pressing
  **Manage it** makes it `adopting` until the session exists (`adopted`);
  **Not a game session** makes it `dismissed`. One whose event is gone or has
  begun is `closed`. The last three are final: the event is never asked
  about again.

  The prompt's message is synced like a session's (`sync_version`), by
  `TableTime.Discord.PromptSync`, which also reads the event again: the
  snapshot here is what the prompt shows.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine, AshOban]

  require Logger

  alias TableTime.Discord.Adoption
  alias TableTime.Discord.EventFields
  alias TableTime.Discord.JobResult
  alias TableTime.Discord.PromptSync
  alias TableTime.Scheduling.Changes

  # https://discord.com/developers/docs/resources/guild-scheduled-event
  @external 3
  @scheduled 1

  @final [:adopted, :dismissed, :closed]

  postgres do
    table "event_prompts"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
      reference :session, on_delete: :nilify
      reference :list, on_delete: :nilify
      reference :pressed_by, on_delete: :nilify
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:waiting]
    default_initial_state :waiting

    transitions do
      transition :open, from: [:waiting, :open], to: :open
      transition :wait, from: [:waiting, :open, :adopting], to: :waiting
      transition :close, from: [:waiting, :open, :adopting], to: :closed
      transition :dismiss, from: :open, to: :dismissed
      transition :request_adoption, from: :open, to: :adopting
      transition :adoption_failed, from: :adopting, to: :open
      transition :missing_permission, from: :adopting, to: :open
      transition :mark_adopted, from: :adopting, to: :adopted
    end
  end

  # Like `Session`'s triggers: see there.
  oban do
    use_tenant_from_record? true

    triggers do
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

      # Pressing Manage it; the job makes the session.
      trigger :adopt do
        action :adopt
        read_action :for_triggers
        queue :discord
        scheduler_queue :discord
        scheduler_cron "* * * * *"
        max_attempts 5
        on_error :adoption_failed
        worker_module_name __MODULE__.Adopt.Worker
        scheduler_module_name __MODULE__.Adopt.Scheduler
        where expr(status == :adopting and guild.active?)
      end

      # Nothing on Discord says when an event begins, so the clock does.
      trigger :close_begun do
        action :close
        read_action :for_triggers
        queue :default
        scheduler_queue :default
        scheduler_cron "*/5 * * * *"
        worker_module_name __MODULE__.CloseBegun.Worker
        scheduler_module_name __MODULE__.CloseBegun.Scheduler
        where expr(status in [:waiting, :open] and starts_at <= now())
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Prompts of every guild, for AshOban's schedulers."
      multitenancy :allow_global
      pagination keyset?: true, required?: false
    end

    read :pending_for_event do
      description "The prompt about this Discord event, unless it's done with."
      argument :discord_event_id, :integer, allow_nil?: false
      get? true
      filter expr(discord_event_id == ^arg(:discord_event_id) and status not in ^@final)
    end

    create :sighted do
      description """
      Records an event the bot has heard of, unless it's known already: then
      the existing prompt is returned untouched.
      """

      accept [:discord_event_id]
      upsert? true
      upsert_identity :unique_event
      upsert_fields []
      change run_oban_trigger(:sync_discord)
    end

    create :listed do
      description """
      Records an event catching up found, as a line on a list: what the
      event looks like is known already, so it starts open and synced.
      """

      accept [
        :discord_event_id,
        :list_id,
        :creator_discord_id,
        :name,
        :location,
        :starts_at,
        :ends_at
      ]

      upsert? true
      upsert_identity :unique_event
      upsert_fields []
      change set_attribute(:status, :open)
      change set_attribute(:discord_synced_version, 1)
    end

    update :request_sync do
      description "Marks the prompt for a sync: its event may have changed."
      change Changes.BumpSyncVersion
    end

    action :sync_to_discord do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> PromptSync.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    update :record_snapshot do
      description "Keeps what the event looks like now, for the prompt to show."
      accept [:creator_discord_id, :name, :location, :starts_at, :ends_at]
    end

    update :open do
      change transition_state(:open)
    end

    update :wait do
      change transition_state(:waiting)
    end

    update :close do
      description "The event is gone or has begun: the prompt goes away for good."
      require_atomic? false
      change transition_state(:closed)
      change Changes.BumpSyncVersion
    end

    update :dismiss do
      description "Not a game session: the event is left alone for good."
      require_atomic? false
      change transition_state(:dismissed)
      change Changes.BumpSyncVersion
    end

    update :request_adoption do
      description "Manage it: the event is to become a session, which the `:adopt` job makes."
      require_atomic? false
      change transition_state(:adopting)
      change relate_actor(:pressed_by)
      change set_attribute(:missing_permission?, false)
      change Changes.BumpSyncVersion

      change after_action(fn _changeset, prompt, _context ->
               AshOban.run_trigger(prompt, :adopt)
               {:ok, prompt}
             end)
    end

    action :adopt do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> Adoption.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    update :adoption_failed do
      description "The `:adopt` job kept failing: it can be pressed again."
      require_atomic? false
      # AshOban passes the last attempt's error.
      argument :error, :term
      change transition_state(:open)
      change Changes.BumpSyncVersion

      change after_action(fn changeset, prompt, _context ->
               error = Ash.Changeset.get_argument(changeset, :error)
               reason = if is_exception(error), do: Exception.message(error), else: inspect(error)
               Logger.warning("Couldn't take over event prompt #{prompt.id}: #{reason}")
               {:ok, prompt}
             end)
    end

    update :missing_permission do
      description "The bot may not edit the event: the prompt says so, and can be pressed again."
      require_atomic? false
      change transition_state(:open)
      change set_attribute(:missing_permission?, true)
      change Changes.BumpSyncVersion
    end

    update :mark_adopted do
      description "The session exists. A single prompt's message is the session's now."
      require_atomic? false
      argument :session_id, :uuid, allow_nil?: false
      change transition_state(:adopted)
      change set_attribute(:session_id, arg(:session_id))
      change set_attribute(:discord_message_id, nil)
      change set_attribute(:discord_channel_id, nil)
      # A list it's on shows it as a session now.
      change Changes.BumpSyncVersion
    end

    update :record_discord_ids do
      accept [:discord_message_id, :discord_channel_id]
    end

    update :mark_synced do
      argument :version, :integer, allow_nil?: false
      change set_attribute(:discord_synced_version, arg(:version))
    end
  end

  policies do
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    # The event's creator answers, or a moderator.
    policy action([:dismiss, :request_adoption]) do
      authorize_if expr(creator_discord_id == ^actor(:discord_id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([
             :sighted,
             :listed,
             :request_sync,
             :adopt,
             :adoption_failed,
             :missing_permission,
             :mark_adopted,
             :sync_to_discord,
             :record_snapshot,
             :open,
             :wait,
             :close,
             :record_discord_ids,
             :mark_synced
           ]) do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :attribute
    attribute :guild_id
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :discord_event_id, :integer do
      allow_nil? false
      public? true
    end

    attribute :creator_discord_id, :integer do
      description "Who made the event; the one pinged, and who may answer."
      public? true
    end

    attribute :name, :string, public?: true
    attribute :location, :string, public?: true
    attribute :starts_at, :utc_datetime, public?: true
    attribute :ends_at, :utc_datetime, public?: true

    attribute :missing_permission?, :boolean do
      description "Whether taking it over failed for want of Manage Events."
      allow_nil? false
      default false
      public? true
    end

    attribute :discord_message_id, :integer, public?: true

    attribute :discord_channel_id, :integer do
      description "The channel the prompt is in."
      public? true
    end

    # Like the session's: see `Session`.
    attribute :sync_version, :integer do
      allow_nil? false
      default 1
    end

    attribute :discord_synced_version, :integer do
      allow_nil? false
      default 0
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :list, TableTime.Scheduling.PromptList do
      description "The list it's a line on, if catching up found it among many."
      public? true
    end

    belongs_to :session, TableTime.Scheduling.Session do
      description "The session the event became."
      public? true
    end

    belongs_to :pressed_by, TableTime.Accounts.User do
      description "Who pressed Manage it: the host if the creator has left."
      public? true
    end
  end

  identities do
    identity :unique_event, [:discord_event_id]
  end

  @doc "Whether the prompt is done with: its event is never asked about again."
  def final?(prompt), do: prompt.status in @final

  @doc """
  Whether an event could be a session, as far as the event itself says: in
  person, scheduled, not recurring, made by a person (who is known), and not
  begun. Whether it's a session's already is for the caller to check.
  """
  @spec eligible?(EventFields.t(), DateTime.t()) :: boolean()
  def eligible?(fields, now) do
    fields.entity_type == @external and fields.status == @scheduled and not fields.recurring? and
      fields.creator_id != nil and fields.creator_bot? == false and fields.starts_at != nil and
      fields.ends_at != nil and DateTime.after?(fields.starts_at, now)
  end
end

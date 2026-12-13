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

  alias TableTime.Discord.EventFields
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
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:waiting]
    default_initial_state :waiting
    # Reached by the actions that take over or dismiss the event.
    extra_states [:adopting, :adopted, :dismissed]

    transitions do
      transition :open, from: [:waiting, :open], to: :open
      transition :wait, from: [:waiting, :open], to: :waiting
      transition :close, from: [:waiting, :open, :adopting], to: :closed
      transition :dismiss, from: :open, to: :dismissed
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

    update :request_sync do
      description "Marks the prompt for a sync: its event may have changed."
      change Changes.BumpSyncVersion
    end

    action :sync_to_discord do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> TableTime.Discord.PromptSync.run(input.tenant)
        |> TableTime.Discord.JobResult.to_action()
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
    policy action(:dismiss) do
      authorize_if expr(creator_discord_id == ^actor(:discord_id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([
             :sighted,
             :request_sync,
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

defmodule TableTime.Scheduling.PromptList do
  @moduledoc """
  One message asking about several events made by hand at once, instead of a
  prompt each: what catching up posts when it finds many (when the bot joins
  a server or the server is set up). Its lines are `EventPrompt`s with
  `list_id`; each still decides on its own event.

  It's synced like a session (`sync_version`), by
  `TableTime.Discord.ListSync`, and is `done` once no line is left.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshOban]

  require Ash.Query

  alias TableTime.Discord.JobResult
  alias TableTime.Discord.ListSync
  alias TableTime.Scheduling.Changes

  postgres do
    table "prompt_lists"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
    end
  end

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

      # A line for a session stays until its event begins, which nothing
      # announces: the list goes once nothing on it is left to show.
      trigger :expire do
        action :request_sync
        read_action :for_triggers
        queue :default
        scheduler_queue :default
        scheduler_cron "*/15 * * * *"
        worker_module_name __MODULE__.Expire.Worker
        scheduler_module_name __MODULE__.Expire.Scheduler

        where expr(
                status == :open and sync_version <= discord_synced_version and
                  not exists(
                    prompts,
                    status in [:open, :adopting] or
                      (status == :adopted and session.starts_at > now())
                  )
              )
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Lists of every guild, for AshOban's schedulers."
      multitenancy :allow_global
      pagination keyset?: true, required?: false
    end

    read :open do
      description "The list that events found by catching up can join, if one is open."
      get? true
      filter expr(status == :open)
      prepare build(limit: 1)
    end

    create :create do
      change run_oban_trigger(:sync_discord)
    end

    update :request_sync do
      description "Marks the list for a sync: one of its lines changed."
      change Changes.BumpSyncVersion
    end

    action :sync_to_discord do
      argument :primary_key, :map, allow_nil?: false

      run fn input, _context ->
        input.arguments.primary_key["id"]
        |> ListSync.run(input.tenant)
        |> JobResult.to_action()
      end
    end

    update :dismiss_all do
      description "None of these are game sessions: every open line is dismissed."
      require_atomic? false

      change after_action(fn changeset, list, _context ->
               list_id = list.id

               TableTime.Scheduling.EventPrompt
               |> Ash.Query.filter(list_id == ^list_id and status == :open)
               |> Ash.bulk_update!(:dismiss, %{},
                 tenant: changeset.tenant,
                 authorize?: false,
                 strategy: [:stream]
               )

               {:ok, list}
             end)

      change Changes.BumpSyncVersion
    end

    update :record_discord_ids do
      accept [:discord_message_id, :discord_channel_id]
    end

    update :mark_mentioned do
      change set_attribute(:mentioned?, true)
    end

    update :finish do
      change set_attribute(:status, :done)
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

    policy action(:dismiss_all) do
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([
             :create,
             :request_sync,
             :sync_to_discord,
             :record_discord_ids,
             :mark_mentioned,
             :finish,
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

    attribute :status, :atom do
      allow_nil? false
      default :open
      constraints one_of: [:open, :done]
      public? true
    end

    attribute :mentioned?, :boolean do
      description "Whether the creators have been pinged: only the first post does."
      allow_nil? false
      default false
    end

    attribute :discord_message_id, :integer, public?: true
    attribute :discord_channel_id, :integer, public?: true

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

    has_many :prompts, TableTime.Scheduling.EventPrompt do
      destination_attribute :list_id
    end
  end
end

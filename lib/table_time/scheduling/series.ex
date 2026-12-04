defmodule TableTime.Scheduling.Series do
  @moduledoc """
  A recurring game night: what every night of it looks like, and when the
  nights fall (`recurrence`). The nights themselves are ordinary sessions
  with `series_id` set; see `TableTime.Scheduling.Series.Materialise`.

  Times are wall-clock times in the series' time zone, so 19:00 stays 19:00
  across daylight saving changes.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub],
    extensions: [AshStateMachine, AshOban]

  alias TableTime.Scheduling.Changes
  alias TableTime.Scheduling.Series.Materialise

  @horizon_days Application.compile_env!(:table_time, [__MODULE__, :horizon_days])

  @fields [
    :title,
    :description,
    :planned_games,
    :capacity,
    :timezone,
    :start_time,
    :duration_minutes,
    :recurrence,
    :ends_on,
    :venue_id,
    :default_host_id
  ]

  postgres do
    table "series"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
      reference :venue, on_delete: :restrict
      reference :owner, on_delete: :restrict
      reference :default_host, on_delete: :nilify
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:active]
    default_initial_state :active

    transitions do
      transition :pause, from: :active, to: :paused
      transition :resume, from: :paused, to: :active
      transition :end_series, from: [:active, :paused], to: :ended
    end
  end

  # See `TableTime.Scheduling.Session` for how AshOban triggers work. This one
  # books the nights that come into range as days go by.
  oban do
    use_tenant_from_record? true

    triggers do
      trigger :materialise do
        action :materialise
        read_action :for_triggers
        queue :default
        scheduler_queue :default
        scheduler_cron "17 3 * * *"
        worker_module_name __MODULE__.Materialise.Worker
        scheduler_module_name __MODULE__.Materialise.Scheduler

        where expr(
                status == :active and
                  (is_nil(materialised_through) or
                     materialised_through < date_add(today(), ^@horizon_days, :day))
              )
      end
    end
  end

  actions do
    defaults [:read]

    read :for_triggers do
      description "Series of every guild, for AshOban's schedulers."
      multitenancy :allow_global
      pagination keyset?: true, required?: false
    end

    action :materialise do
      argument :primary_key, :map, allow_nil?: false

      # Locks the series row until done, so that an edit saved meanwhile waits
      # instead of the job booking nights on the old rule.
      transaction? true

      run fn input, _context ->
        query =
          __MODULE__
          |> Ash.Query.do_filter(id: input.arguments.primary_key["id"])
          |> Ash.Query.lock(:for_update)

        case Ash.read_one(query, tenant: input.tenant, authorize?: false) do
          {:ok, nil} ->
            :ok

          {:ok, series} ->
            with {:ok, _} <- Materialise.run(series, input.tenant), do: :ok

          error ->
            error
        end
      end
    end

    update :reassign_venue do
      description "Moves the series to another venue when venues are merged."
      accept [:venue_id]
    end

    update :mark_materialised do
      description "Records how far ahead nights have been booked."
      argument :through, :date, allow_nil?: false
      change set_attribute(:materialised_through, arg(:through))
    end

    create :create do
      primary? true
      accept [:starts_on | @fields]

      argument :end_time, :time do
        description "When each night ends, in `timezone`; sets `duration_minutes`."
      end

      change relate_actor(:owner)
      change Changes.SetDuration
      change Changes.DefaultTimezone
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      validate TableTime.Scheduling.Validations.InGuild
      change Changes.MaterialiseOccurrences
    end

    update :update do
      description "Changes the series, and its nights from `from` on (today by default)."
      primary? true
      require_atomic? false
      accept @fields

      argument :from, :date

      argument :end_time, :time do
        description "When each night ends, in `timezone`; sets `duration_minutes`."
      end

      change Changes.SetDuration

      validate attribute_in(:status, [:active, :paused]),
        message: "an ended series can't be changed"

      validate {TableTime.Validations.TimeZone, attribute: :timezone}
      validate TableTime.Scheduling.Validations.InGuild
      change Changes.PropagateToOccurrences
    end

    update :pause do
      require_atomic? false
      change transition_state(:paused)
      change Changes.WindDownOccurrences
    end

    update :resume do
      require_atomic? false
      change transition_state(:active)
      change Changes.MaterialiseOccurrences
    end

    update :end_series do
      require_atomic? false
      change transition_state(:ended)
      change {Changes.WindDownOccurrences, end?: true}
    end
  end

  policies do
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action([:update, :pause, :resume, :end_series]) do
      authorize_if expr(owner_id == ^actor(:id))
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}
    end

    policy action([:mark_materialised, :reassign_venue]) do
      forbid_if always()
    end
  end

  # See `TableTime.Scheduling.topic/2`.
  pub_sub do
    module Phoenix.PubSub
    name TableTime.PubSub
    prefix "guild"

    publish_all :create, [:guild_id, "series"]
    publish_all :update, [:guild_id, "series"]
    publish_all :destroy, [:guild_id, "series"]
  end

  validations do
    validate compare(:ends_on, greater_than_or_equal_to: :starts_on),
      where: present(:ends_on),
      message: "must be on or after the first night"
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

    attribute :planned_games, {:array, :string} do
      allow_nil? false
      default []
      public? true
    end

    attribute :capacity, :integer do
      description "How many can join each night; no limit when empty."
      public? true
      constraints min: 1, max: 10_000
    end

    attribute :timezone, :string do
      description "The IANA time zone the nights' times are in."
      allow_nil? false
      public? true
    end

    attribute :start_time, :time do
      description "When each night starts, in `timezone`."
      allow_nil? false
      public? true
    end

    attribute :duration_minutes, :integer do
      description "How long each night lasts, in real elapsed time."
      allow_nil? false
      public? true
      constraints min: 1, max: 24 * 60
    end

    attribute :recurrence, TableTime.Scheduling.Recurrence do
      allow_nil? false
      public? true
    end

    attribute :starts_on, :date do
      description "No nights before this date."
      allow_nil? false
      public? true
    end

    attribute :ends_on, :date do
      description "No nights after this date; open-ended when empty."
      public? true
    end

    attribute :materialised_through, :date do
      description "The last date nights have been created up to."
    end

    timestamps()
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :owner, TableTime.Accounts.User do
      allow_nil? false
      public? true
    end

    belongs_to :default_host, TableTime.Accounts.User do
      description "Who hosts each night unless someone else does; nights ask for a volunteer when empty."
      public? true
    end

    belongs_to :venue, TableTime.Scheduling.Venue do
      allow_nil? false
      public? true
    end

    has_many :sessions, TableTime.Scheduling.Session do
      public? true
    end
  end

  # An aggregate is computed from related records, in the same query.
  aggregates do
    first :next_night_at, :sessions, :starts_at do
      description "When the next scheduled night starts."
      filter expr(status == :scheduled and starts_at > now())
      sort starts_at: :asc
    end
  end
end

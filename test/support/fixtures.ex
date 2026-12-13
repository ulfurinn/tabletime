defmodule TableTime.Fixtures do
  @moduledoc """
  Test data built through the real actions, with authorization skipped.
  """

  import Ecto.Query, only: [from: 2]

  alias TableTime.Accounts
  alias TableTime.Scheduling

  def unique_discord_id, do: System.unique_integer([:positive, :monotonic]) + 100_000

  def guild_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)

    guild =
      Scheduling.provision_guild!(
        Map.get(attrs, :discord_id, unique_discord_id()),
        Map.get(attrs, :name, "Guild"),
        authorize?: false
      )

    case Map.take(attrs, [
           :default_timezone,
           :late_change_window_hours,
           :series_discord_lookahead,
           :nudge_days_before
         ]) do
      settings when settings == %{} -> guild
      settings -> Scheduling.update_guild_settings!(guild, settings, authorize?: false)
    end
  end

  @doc """
  A guild where `/tabletime-setup` has been run. The catch-up on its Discord
  events that setup asks for is dropped: tests that drain the queue would
  run it against stubs that know nothing of events.
  """
  def set_up_guild_fixture(attrs \\ %{}) do
    {setup, attrs} = attrs |> Map.new() |> Map.split([:booking_channel_id, :default_timezone])

    guild =
      Scheduling.setup_guild!(
        guild_fixture(attrs),
        Enum.into(setup, %{booking_channel_id: unique_discord_id(), default_timezone: "Etc/UTC"}),
        authorize?: false
      )

    TableTime.Repo.delete_all(
      from j in Oban.Job,
        where:
          like(j.worker, "%CatchUpEvents%") and
            fragment("?->'primary_key'->>'id'", j.args) == ^guild.id
    )

    guild
  end

  def user_fixture(attrs \\ %{}) do
    discord_id = unique_discord_id()

    Accounts.upsert_user_from_discord!(
      Enum.into(attrs, %{discord_id: discord_id, username: "user#{discord_id}"}),
      authorize?: false
    )
  end

  def membership_fixture(user, guild, attrs \\ %{}) do
    Accounts.sync_guild_membership!(
      Enum.into(attrs, %{user_id: user.id, guild_id: guild.id}),
      authorize?: false
    )
  end

  @doc "A user who is a member of `guild`."
  def member_fixture(guild, attrs \\ %{}) do
    {membership_attrs, user_attrs} =
      attrs |> Map.new() |> Map.split([:manage_events?, :manage_guild?, :nickname])

    user = user_fixture(user_attrs)
    membership_fixture(user, guild, membership_attrs)
    user
  end

  def venue_fixture(guild, attrs \\ %{}) do
    Scheduling.create_venue!(Enum.into(attrs, %{name: "Game café"}),
      tenant: guild,
      authorize?: false
    )
  end

  @doc "Wall-clock time `days` from now at `hour`:00, for `*_local` arguments."
  def local_in(days, hour \\ 19) do
    Date.utc_today() |> Date.add(days) |> NaiveDateTime.new!(Time.new!(hour, 0, 0))
  end

  @doc """
  A time zone whose date isn't UTC's right now, for checking that a local
  day is taken in its zone: UTC−12 until 11:00 UTC, UTC+14 from then on,
  which leaves an hour either way before the dates would agree.
  """
  def zone_off_utc_date do
    if DateTime.utc_now().hour < 11, do: "Etc/GMT+12", else: "Etc/GMT-14"
  end

  @doc "Attributes for a weekly series, two days of the week after today."
  def series_attrs(guild, attrs \\ %{}) do
    attrs = Map.new(attrs)
    today = Scheduling.today(Map.get(attrs, :timezone, guild.default_timezone))
    weekday = Integer.mod(Date.day_of_week(today) + 1, 7) + 1

    Enum.into(attrs, %{
      title: "Weekly night",
      venue_id: Map.get_lazy(attrs, :venue_id, fn -> venue_fixture(guild).id end),
      recurrence: %{frequency: :weekly, interval: 1, weekday: weekday},
      start_time: ~T[19:00:00],
      duration_minutes: 240,
      starts_on: today
    })
  end

  def series_fixture(guild, owner, attrs \\ %{}) do
    Scheduling.create_series!(series_attrs(guild, attrs),
      actor: owner,
      tenant: guild,
      authorize?: false
    )
  end

  @doc "An open poll on `session` with `dates` as its days, opened by `organiser`."
  def date_poll_fixture(guild, organiser, session, dates) do
    Scheduling.open_date_poll!(%{session_id: session.id, dates: dates},
      actor: organiser,
      tenant: guild,
      authorize?: false
    )
  end

  def session_fixture(guild, host, attrs \\ %{}) do
    attrs = Map.new(attrs)
    venue_id = Map.get_lazy(attrs, :venue_id, fn -> venue_fixture(guild).id end)

    Scheduling.create_session!(
      Enum.into(attrs, %{
        title: "Game night",
        venue_id: venue_id,
        starts_at_local: local_in(7, 18),
        ends_at_local: local_in(7, 23)
      }),
      actor: host,
      tenant: guild,
      authorize?: false
    )
  end
end

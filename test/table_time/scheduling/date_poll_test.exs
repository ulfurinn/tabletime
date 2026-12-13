defmodule TableTime.Scheduling.DatePollTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session
  alias TableTime.TimeTravel

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    member = member_fixture(guild)
    session = session_fixture(guild, host)
    %{guild: guild, host: host, member: member, session: session}
  end

  defp days(offsets), do: Enum.map(offsets, &Date.add(Date.utc_today(), &1))

  defp open(ctx, dates, opts \\ []) do
    session = Keyword.get(opts, :session, ctx.session)

    Scheduling.open_date_poll(
      %{session_id: session.id, dates: dates, closes_at: opts[:closes_at]},
      actor: Keyword.get(opts, :actor, ctx.host),
      tenant: ctx.guild
    )
  end

  defp open_poll(ctx, session),
    do: Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)

  defp options(ctx, poll) do
    poll
    |> Ash.load!([options: [:starts_at, :vote_count]], tenant: ctx.guild, authorize?: false)
    |> Map.fetch!(:options)
  end

  defp reload(ctx, session),
    do: Ash.get!(Session, session.id, tenant: ctx.guild, authorize?: false)

  defp series_nights(ctx, series) do
    Session
    |> Ash.Query.filter(series_id == ^series.id)
    |> Ash.Query.sort(occurrence_date: :asc)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
  end

  test "opens a poll with its days", ctx do
    assert {:ok, poll} = open(ctx, days([9, 5, 6]))

    assert poll.status == :open
    options = options(ctx, poll)
    assert Enum.map(options, & &1.date) == days([5, 6, 9])

    earliest = options |> Enum.map(& &1.starts_at) |> Enum.min(DateTime)
    assert poll.closes_at == DateTime.add(earliest, -24, :hour)

    assert Scheduling.get_open_poll!(ctx.session.id, actor: ctx.member, tenant: ctx.guild).id ==
             poll.id

    assert reload(ctx, ctx.session)
           |> Ash.load!(:day_pending?, authorize?: false)
           |> Map.get(:day_pending?)
  end

  test "refuses fewer than 2 or more than 10 days, repeats and past days", ctx do
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([5]))
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days(Enum.to_list(5..15)))
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([5, 5, 6]))
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([-1, 5]))
  end

  test "refuses a deadline after the earliest day or in the past", ctx do
    late = DateTime.new!(Date.add(Date.utc_today(), 5), ~T[23:00:00])
    past = DateTime.add(DateTime.utc_now(), -1, :hour)

    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([5, 6]), closes_at: late)
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([5, 6]), closes_at: past)

    soon = DateTime.utc_now() |> DateTime.add(1, :day) |> DateTime.truncate(:second)
    assert {:ok, poll} = open(ctx, days([5, 6]), closes_at: soon)
    assert poll.closes_at == soon
  end

  test "the deadline is no later than the session's own day", ctx do
    # The session is on day 7: a poll on later days still closes before it.
    assert {:ok, poll} = open(ctx, days([8, 9]))
    assert poll.closes_at == DateTime.add(ctx.session.starts_at, -24, :hour)

    other = session_fixture(ctx.guild, ctx.host)
    late = DateTime.add(other.starts_at, 1, :hour)

    assert {:error, %Ash.Error.Invalid{} = error} =
             open(ctx, days([8, 9]), session: other, closes_at: late)

    assert Exception.message(error) =~ "must be no later than the session's start"
  end

  test "the deadline falls back to an hour from now, but not past the session", ctx do
    soon = DateTime.utc_now() |> DateTime.add(3, :hour) |> DateTime.truncate(:second)
    TimeTravel.set(ctx.session, starts_at: soon, ends_at: DateTime.add(soon, 4, :hour))

    assert {:ok, poll} = open(ctx, days([8, 9]))
    assert DateTime.diff(poll.closes_at, DateTime.utc_now()) in 3590..3600

    other = session_fixture(ctx.guild, ctx.host)
    imminent = DateTime.utc_now() |> DateTime.add(30, :minute) |> DateTime.truncate(:second)
    TimeTravel.set(other, starts_at: imminent, ends_at: DateTime.add(imminent, 4, :hour))

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             open(ctx, days([8, 9]), session: other)

    assert error.message == "The session starts too soon for a vote on its day"
  end

  test "refuses a second open poll on the same session", ctx do
    assert {:ok, _} = open(ctx, days([5, 6]))
    assert {:error, %Ash.Error.Invalid{}} = open(ctx, days([7, 8]))
  end

  test "refuses a day that is another night of the same series", ctx do
    series = series_fixture(ctx.guild, ctx.host, %{default_host_id: ctx.host.id})
    [first, second | _] = series_nights(ctx, series)

    assert {:error, %Ash.Error.Invalid{}} =
             open(ctx, [first.occurrence_date, second.occurrence_date], session: first)

    assert {:ok, _} =
             open(ctx, [first.occurrence_date, Date.add(first.occurrence_date, 1)],
               session: first
             )
  end

  test "detaches a series night and bumps its versions", ctx do
    series = series_fixture(ctx.guild, ctx.host, %{default_host_id: ctx.host.id})
    [night | _] = series_nights(ctx, series)
    refute night.detached?

    assert {:ok, _} =
             open(ctx, [night.occurrence_date, Date.add(night.occurrence_date, 1)],
               session: night
             )

    after_open = reload(ctx, night)
    assert after_open.detached?
    assert after_open.sync_version > night.sync_version
    assert after_open.calendar_sequence > night.calendar_sequence
  end

  test "only the organiser may open one", ctx do
    moderator = member_fixture(ctx.guild, %{manage_events?: true})

    assert {:error, %Ash.Error.Forbidden{}} = open(ctx, days([5, 6]), actor: ctx.member)
    assert {:ok, _} = open(ctx, days([5, 6]), actor: ctx.host)

    other = session_fixture(ctx.guild, ctx.host)
    assert {:ok, _} = open(ctx, days([5, 6]), actor: moderator, session: other)

    owner = member_fixture(ctx.guild)
    series = series_fixture(ctx.guild, owner)
    [night | _] = series_nights(ctx, series)
    assert night.host_id == nil
    dates = [night.occurrence_date, Date.add(night.occurrence_date, 1)]

    assert {:error, %Ash.Error.Forbidden{}} =
             open(ctx, dates, actor: ctx.member, session: night)

    assert {:ok, _} = open(ctx, dates, actor: owner, session: night)
  end

  describe "internal actions are forbidden to members" do
    setup ctx do
      poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
      %{poll: poll, option: hd(options(ctx, poll))}
    end

    test "on a poll", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.poll
               |> Ash.Changeset.for_update(:request_sync, %{},
                 actor: ctx.member,
                 tenant: ctx.guild
               )
               |> Ash.update()
    end

    test "on a poll's day", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.DatePollOption
               |> Ash.Changeset.for_create(
                 :create,
                 %{poll_id: ctx.poll.id, date: days([9]) |> hd()},
                 actor: ctx.member,
                 tenant: ctx.guild
               )
               |> Ash.create()
    end

    test "on a vote", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.DatePollVote
               |> Ash.Changeset.for_create(:cast, %{option_id: ctx.option.id},
                 actor: ctx.member,
                 tenant: ctx.guild
               )
               |> Ash.create()
    end
  end

  test "a member's vote toggles", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [option | _] = options(ctx, poll)

    assert {:ok, :voted} =
             Scheduling.toggle_day_vote(option.id, actor: ctx.member, tenant: ctx.guild)

    voted = open_poll(ctx, ctx.session)
    assert hd(voted.options).vote_count == 1
    assert voted.sync_version > poll.sync_version

    assert {:ok, :unvoted} =
             Scheduling.toggle_day_vote(option.id, actor: ctx.member, tenant: ctx.guild)

    assert hd(open_poll(ctx, ctx.session).options).vote_count == 0
  end

  test "voting on a closed poll is refused", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [option | _] = options(ctx, poll)
    TimeTravel.set(poll, status: "decided")

    assert {:error, %Ash.Error.Invalid{} = error} =
             Scheduling.toggle_day_vote(option.id, actor: ctx.member, tenant: ctx.guild)

    assert [%{message: "The vote is over"}] = error.errors
    # What people see: Ash adds the full stop, once.
    assert Exception.message(error) =~
             ~r/option_id: The vote is over\.$/m
  end

  test "voting on a day that has started is refused", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [option | _] = options(ctx, poll)
    TimeTravel.set(option, date: Date.add(Date.utc_today(), -1))

    assert {:error, %Ash.Error.Invalid{}} =
             Scheduling.toggle_day_vote(option.id, actor: ctx.member, tenant: ctx.guild)
  end

  test "a day across a DST change keeps its wall-clock start", ctx do
    change_day = next_october_change()
    before = Date.add(change_day, -7)

    session =
      session_fixture(ctx.guild, ctx.host, %{
        timezone: "Europe/Stockholm",
        starts_at_local: NaiveDateTime.new!(before, ~T[19:00:00]),
        ends_at_local: NaiveDateTime.new!(before, ~T[23:00:00])
      })

    poll = date_poll_fixture(ctx.guild, ctx.host, session, [before, change_day])
    [summer, winter] = options(ctx, poll)

    local = fn option ->
      option.starts_at |> DateTime.shift_zone!("Europe/Stockholm") |> DateTime.to_time()
    end

    assert local.(summer) == ~T[19:00:00]
    assert local.(winter) == ~T[19:00:00]
    assert winter.starts_at.hour == summer.starts_at.hour + 1
  end

  # The last Sunday of October, when Europe leaves summer time, at least a
  # week and a day away.
  defp next_october_change do
    today = Date.utc_today()

    [today.year, today.year + 1]
    |> Enum.map(fn year ->
      last = ~D[2000-10-31] |> Map.put(:year, year)
      Date.add(last, -rem(Date.day_of_week(last), 7))
    end)
    |> Enum.find(&(Date.diff(&1, today) > 8))
  end
end

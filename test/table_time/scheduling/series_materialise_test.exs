defmodule TableTime.Scheduling.SeriesMaterialiseTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.{Recurrence, Series, Session}
  alias TableTime.Scheduling.Series.Materialise

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Berlin"})
    owner = member_fixture(guild)
    %{guild: guild, owner: owner}
  end

  defp nights(ctx, series) do
    Session
    |> Ash.Query.filter(series_id == ^series.id)
    |> Ash.Query.sort(occurrence_date: :asc)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
  end

  # The last `weekday` of `month` in the first year when it's still ahead.
  defp next_last(month, weekday) do
    today = today()
    rule = %Recurrence{frequency: :monthly_nth_weekday, weekday: weekday, nth: -1}

    Recurrence.dates(rule, today, today, Date.add(today, 800))
    |> Enum.find(&(&1.month == month and Date.diff(&1, today) > 20))
  end

  # The guild's, and so its series', today.
  defp today, do: Scheduling.today("Europe/Berlin")

  defp local(session, tz), do: DateTime.shift_zone!(session.starts_at, tz)

  test "creating a series books its nights for the next 56 days", ctx do
    host = member_fixture(ctx.guild)
    series = series_fixture(ctx.guild, ctx.owner, %{default_host_id: host.id})
    nights = nights(ctx, series)

    expected =
      Recurrence.dates(
        series.recurrence,
        series.starts_on,
        today(),
        Date.add(today(), 56)
      )

    assert Enum.map(nights, & &1.occurrence_date) == expected
    assert length(nights) in 8..9

    for night <- nights do
      assert night.title == series.title
      assert night.venue_id == series.venue_id
      assert night.host_id == host.id
      assert night.timezone == "Europe/Berlin"
      assert night.status == :scheduled
      refute night.detached?
      assert DateTime.diff(night.ends_at, night.starts_at, :minute) == 240

      assert Time.truncate(DateTime.to_time(local(night, "Europe/Berlin")), :second) ==
               ~T[19:00:00]
    end

    assert Ash.reload!(series, tenant: ctx.guild, authorize?: false).materialised_through ==
             Date.add(today(), 56)
  end

  test "nights are booked 56 days ahead of today in the series' zone", ctx do
    zone = zone_off_utc_date()
    series = series_fixture(ctx.guild, ctx.owner, %{timezone: zone})

    assert Ash.reload!(series, tenant: ctx.guild, authorize?: false).materialised_through ==
             Date.add(Scheduling.today(zone), 56)
  end

  test "nights have no host when the series has none", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    assert Enum.all?(nights(ctx, series), &is_nil(&1.host_id))
  end

  test "19:00 stays 19:00 across the autumn clock change", ctx do
    change = next_last(10, 7)
    today = Date.add(change, -14)
    weekday = Date.day_of_week(Date.add(change, -2))

    series =
      series_fixture(ctx.guild, ctx.owner, %{
        starts_on: today,
        recurrence: %{frequency: :weekly, interval: 1, weekday: weekday}
      })

    {:ok, _} = Materialise.run(series, ctx.guild, today: today)

    nights = nights(ctx, series) |> Enum.filter(&Date.after?(&1.occurrence_date, today))
    assert length(nights) >= 4

    for night <- nights do
      assert local(night, "Europe/Berlin").hour == 19
    end

    {before, later} = Enum.split_with(nights, &Date.before?(&1.occurrence_date, change))
    assert Enum.all?(before, &(&1.starts_at.hour == 17))
    assert Enum.all?(later, &(&1.starts_at.hour == 18))
    assert before != [] and later != []
  end

  test "a start in the spring-forward gap moves past it that night only", ctx do
    change = next_last(3, 7)
    today = Date.add(change, -10)

    series =
      series_fixture(ctx.guild, ctx.owner, %{
        starts_on: today,
        start_time: ~T[02:30:00],
        recurrence: %{frequency: :weekly, interval: 1, weekday: 7}
      })

    {:ok, _} = Materialise.run(series, ctx.guild, today: today)

    by_date = Map.new(nights(ctx, series), &{&1.occurrence_date, local(&1, "Europe/Berlin")})

    assert {by_date[change].hour, by_date[change].minute} == {3, 0}
    next = by_date[Date.add(change, 7)]
    assert {next.hour, next.minute} == {2, 30}
  end

  test "running again books nothing twice", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    before = nights(ctx, series)

    assert {:ok, _} = Materialise.run(series, ctx.guild)
    assert length(nights(ctx, series)) == length(before)
  end

  test "two runs at once book each night once", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    later = Date.add(today(), 30)

    results =
      [
        Task.async(fn -> Materialise.run(series, ctx.guild, today: later) end),
        Task.async(fn -> Materialise.run(series, ctx.guild, today: later) end)
      ]
      |> Task.await_many()

    assert [{:ok, _}, {:ok, _}] = results
    dates = Enum.map(nights(ctx, series), & &1.occurrence_date)
    assert dates == Enum.uniq(dates)
  end

  test "a cancelled night isn't booked again", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    [first | _] = nights(ctx, series)
    Scheduling.cancel_session!(first, tenant: ctx.guild, authorize?: false)

    {:ok, _} = Materialise.run(series, ctx.guild)

    assert [%{status: :cancelled}] =
             Enum.filter(nights(ctx, series), &(&1.occurrence_date == first.occurrence_date))
  end

  test "nights stop at the end date", ctx do
    ends_on = Date.add(today(), 20)
    series = series_fixture(ctx.guild, ctx.owner, %{ends_on: ends_on})

    assert Enum.all?(nights(ctx, series), &(not Date.after?(&1.occurrence_date, ends_on)))
  end

  test "the daily trigger books the nights that come into range", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    last = nights(ctx, series) |> List.last()

    TableTime.Repo.query!("DELETE FROM sessions WHERE id = $1", [Ecto.UUID.dump!(last.id)])

    TableTime.Repo.query!("UPDATE series SET materialised_through = $1 WHERE id = $2", [
      Date.add(today(), -1),
      Ecto.UUID.dump!(series.id)
    ])

    AshOban.Test.schedule_and_run_triggers({Series, :materialise})

    assert List.last(nights(ctx, series)).occurrence_date == last.occurrence_date
  end
end

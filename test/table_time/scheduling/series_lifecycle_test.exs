defmodule TableTime.Scheduling.SeriesLifecycleTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.{Series, Session}

  setup do
    guild = guild_fixture()
    owner = member_fixture(guild)
    series = series_fixture(guild, owner)
    %{guild: guild, owner: owner, series: series, opts: [actor: owner, tenant: guild]}
  end

  defp by_date(ctx) do
    Session
    |> Ash.Query.filter(series_id == ^ctx.series.id)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
    |> Map.new(&{&1.occurrence_date, &1})
  end

  test "pausing cancels nights people joined and removes the empty ones", ctx do
    [first, second | _] = by_date(ctx) |> Map.values() |> Enum.sort_by(& &1.starts_at, DateTime)
    Scheduling.join_session!(first.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)
    Scheduling.update_session!(second, %{title: "Own"}, ctx.opts)

    Scheduling.pause_series!(ctx.series, ctx.opts)

    assert [%{status: :cancelled, occurrence_date: date}] = Map.values(by_date(ctx))
    assert date == first.occurrence_date
  end

  test "pausing cancels a night someone took on hosting", ctx do
    [first | _] = by_date(ctx) |> Map.values() |> Enum.sort_by(& &1.starts_at, DateTime)
    Scheduling.claim_host!(first, actor: member_fixture(ctx.guild), tenant: ctx.guild)

    Scheduling.pause_series!(ctx.series, ctx.opts)

    assert by_date(ctx)[first.occurrence_date].status == :cancelled
  end

  test "pausing cancels a night whose day is voted on, with its poll", ctx do
    [first, second | _] = by_date(ctx) |> Map.values() |> Enum.sort_by(& &1.starts_at, DateTime)

    poll =
      date_poll_fixture(ctx.guild, ctx.owner, first, [
        first.occurrence_date,
        Date.add(first.occurrence_date, 1)
      ])

    # A closed poll whose message is on Discord: that message is to be updated.
    closed =
      date_poll_fixture(ctx.guild, ctx.owner, second, [
        second.occurrence_date,
        Date.add(second.occurrence_date, 1)
      ])

    Scheduling.cancel_date_poll!(closed, ctx.opts)
    TableTime.TimeTravel.set(closed, discord_message_id: 42)

    Scheduling.pause_series!(ctx.series, ctx.opts)

    nights = by_date(ctx)
    assert nights[first.occurrence_date].status == :cancelled
    assert nights[second.occurrence_date].status == :cancelled

    cancelled =
      Ash.get!(TableTime.Scheduling.DatePoll, poll.id, tenant: ctx.guild, authorize?: false)

    assert cancelled.status == :cancelled
    assert cancelled.sync_version > poll.sync_version
  end

  test "resuming books the removed nights again, but not the cancelled one", ctx do
    nights = by_date(ctx)
    [first | _] = nights |> Map.values() |> Enum.sort_by(& &1.starts_at, DateTime)
    Scheduling.join_session!(first.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)

    paused = Scheduling.pause_series!(ctx.series, ctx.opts)
    Scheduling.resume_series!(paused, ctx.opts)

    after_resume = by_date(ctx)
    assert Map.keys(after_resume) |> Enum.sort(Date) == Map.keys(nights) |> Enum.sort(Date)
    assert after_resume[first.occurrence_date].status == :cancelled

    assert after_resume
           |> Map.delete(first.occurrence_date)
           |> Map.values()
           |> Enum.all?(&(&1.status == :scheduled))
  end

  test "ending ends a series on the day it is in the series' zone", ctx do
    zone = zone_off_utc_date()
    series = series_fixture(ctx.guild, ctx.owner, %{timezone: zone})
    TableTime.TimeTravel.set(series, starts_on: Date.add(Scheduling.today(zone), -30))
    series = Ash.reload!(series, tenant: ctx.guild, authorize?: false)

    assert Scheduling.end_series!(series, ctx.opts).ends_on == Scheduling.today(zone)
  end

  test "ending stops the series for good", ctx do
    ended = Scheduling.end_series!(ctx.series, ctx.opts)

    assert ended.ends_on == Scheduling.today(ctx.series.timezone)
    assert by_date(ctx) == %{}
    assert {:error, _} = Scheduling.resume_series(ended, ctx.opts)

    TableTime.Repo.query!("UPDATE series SET materialised_through = NULL WHERE id = $1", [
      Ecto.UUID.dump!(ctx.series.id)
    ])

    AshOban.Test.schedule_and_run_triggers({Series, :materialise})
    assert by_date(ctx) == %{}
  end
end

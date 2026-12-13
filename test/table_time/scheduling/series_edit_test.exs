defmodule TableTime.Scheduling.SeriesEditTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Series.Propagation
  alias TableTime.Scheduling.Session

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Berlin", late_change_window_hours: 96})
    owner = member_fixture(guild)
    series = series_fixture(guild, owner, %{default_host_id: owner.id})
    %{guild: guild, owner: owner, series: series}
  end

  defp nights(ctx) do
    Session
    |> Ash.Query.filter(series_id == ^ctx.series.id)
    |> Ash.Query.sort(occurrence_date: :asc)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
  end

  defp by_date(ctx), do: Map.new(nights(ctx), &{&1.occurrence_date, &1})

  defp edit(ctx, attrs, opts \\ []) do
    Scheduling.update_series!(ctx.series, Map.merge(attrs, Map.new(opts)),
      actor: ctx.owner,
      tenant: ctx.guild
    )
  end

  defp local_time(session),
    do: session.starts_at |> DateTime.shift_zone!("Europe/Berlin") |> DateTime.to_time()

  defp weekday_after(weekday), do: Integer.mod(weekday, 7) + 1

  test "editing one night detaches it, and a series edit then leaves it alone", ctx do
    [first, second | _] = nights(ctx)

    detached =
      Scheduling.update_session!(first, %{title: "Special"}, actor: ctx.owner, tenant: ctx.guild)

    assert detached.detached?

    edit(ctx, %{title: "Renamed", start_time: ~T[20:00:00]}, from: first.occurrence_date)

    nights = by_date(ctx)
    assert nights[first.occurrence_date].title == "Special"
    assert local_time(nights[first.occurrence_date]) == ~T[19:00:00]
    assert nights[second.occurrence_date].title == "Renamed"
    assert local_time(nights[second.occurrence_date]) == ~T[20:00:00]
    refute nights[second.occurrence_date].detached?
  end

  test "a time change keeps everyone on every night", ctx do
    goer = member_fixture(ctx.guild)

    for night <- nights(ctx),
        do: Scheduling.join_session!(night.id, actor: goer, tenant: ctx.guild)

    edit(ctx, %{start_time: ~T[18:30:00]})

    for night <- nights(ctx) do
      assert night.status == :scheduled
      assert local_time(night) == ~T[18:30:00]

      assert [_] =
               Scheduling.list_participants!(
                 tenant: ctx.guild,
                 authorize?: false,
                 query: [filter: [session_id: night.id]]
               )
    end
  end

  test "a time change close to the start is a late change", ctx do
    [first | _] = nights(ctx)
    edit(ctx, %{start_time: ~T[18:00:00]})
    assert by_date(ctx)[first.occurrence_date].late_change?
  end

  test "a weekday change cancels nights people joined and removes empty ones", ctx do
    [first, second | _] = old = nights(ctx)
    Scheduling.join_session!(first.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)

    weekday = weekday_after(ctx.series.recurrence.weekday)
    edit(ctx, %{recurrence: %{frequency: :weekly, interval: 1, weekday: weekday}})

    nights = by_date(ctx)
    assert %{status: :cancelled, late_change?: true} = nights[first.occurrence_date]
    refute Map.has_key?(nights, second.occurrence_date)

    new =
      Enum.reject(
        Map.values(nights),
        &(&1.occurrence_date in Enum.map(old, fn n -> n.occurrence_date end))
      )

    assert new != []
    assert Enum.all?(new, &(Date.day_of_week(&1.occurrence_date) == weekday))
  end

  test "an empty night already on Discord is cancelled, not removed", ctx do
    [first | _] = nights(ctx)
    TableTime.TimeTravel.set(first, discord_message_id: 123)

    edit(ctx, %{
      recurrence: %{
        frequency: :weekly,
        interval: 1,
        weekday: weekday_after(ctx.series.recurrence.weekday)
      }
    })

    assert by_date(ctx)[first.occurrence_date].status == :cancelled
  end

  test "an edit with no `from` starts today in the series' zone", ctx do
    zone = zone_off_utc_date()
    series = series_fixture(ctx.guild, ctx.owner, %{timezone: zone})

    changeset =
      Ash.Changeset.for_update(series, :update, %{title: "Renamed"},
        actor: ctx.owner,
        tenant: ctx.guild
      )

    assert Propagation.from(changeset) == Scheduling.today(zone)
  end

  test "nights before `from` are left alone, and `from` can't be in the past", ctx do
    [first, second | _] = nights(ctx)

    edit(ctx, %{title: "Later"}, from: second.occurrence_date)
    assert by_date(ctx)[first.occurrence_date].title == "Weekly night"
    assert by_date(ctx)[second.occurrence_date].title == "Later"

    TableTime.TimeTravel.ended(first, 1)
    edit(ctx, %{title: "Again"}, from: Date.add(Date.utc_today(), -30))
    assert by_date(ctx)[first.occurrence_date].title == "Weekly night"
    assert by_date(ctx)[second.occurrence_date].title == "Again"
  end

  test "a new default host leaves claimed nights to whoever claimed them", ctx do
    [first, second | _] = nights(ctx)
    other = member_fixture(ctx.guild)
    Scheduling.update_session!(first, %{title: "Mine"}, actor: ctx.owner, tenant: ctx.guild)

    TableTime.TimeTravel.set(second, host_id: Ecto.UUID.dump!(other.id))
    newcomer = member_fixture(ctx.guild)

    edit(ctx, %{default_host_id: newcomer.id})

    nights = by_date(ctx)
    assert nights[second.occurrence_date].host_id == other.id

    rest = nights |> Map.drop([first.occurrence_date, second.occurrence_date]) |> Map.values()
    assert rest != [] and Enum.all?(rest, &(&1.host_id == newcomer.id))
  end

  test "an edit that keeps the rule keeps an every-2-weeks rhythm", ctx do
    weekday = Date.day_of_week(Date.add(Date.utc_today(), 3))

    series =
      series_fixture(ctx.guild, ctx.owner, %{
        recurrence: %{frequency: :weekly, interval: 2, weekday: weekday}
      })

    dates = fn ->
      Session
      |> Ash.Query.filter(series_id == ^series.id and status == :scheduled)
      |> Ash.read!(tenant: ctx.guild, authorize?: false)
      |> Enum.map(& &1.occurrence_date)
      |> Enum.sort(Date)
    end

    before = dates.()

    Scheduling.update_series!(series, %{title: "Renamed", from: Date.add(Date.utc_today(), 5)},
      actor: ctx.owner,
      tenant: ctx.guild
    )

    assert dates.() == before
  end

  test "a later edit keeps the nights booked before an earlier rule change's start", ctx do
    [first, second, third | _] = nights(ctx)
    Scheduling.join_session!(second.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)

    weekday = weekday_after(ctx.series.recurrence.weekday)
    rule = %{frequency: :weekly, interval: 1, weekday: weekday}
    series = edit(ctx, %{recurrence: rule}, from: third.occurrence_date)

    Scheduling.update_series!(series, %{title: "Renamed"}, actor: ctx.owner, tenant: ctx.guild)

    nights = by_date(ctx)
    assert nights[first.occurrence_date].title == "Renamed"
    assert nights[first.occurrence_date].status == :scheduled
    assert nights[second.occurrence_date].title == "Renamed"
    assert nights[second.occurrence_date].status == :scheduled
  end

  test "an ended series can't be edited", ctx do
    Scheduling.end_series!(ctx.series, actor: ctx.owner, tenant: ctx.guild)

    assert {:error, %Ash.Error.Invalid{}} =
             Scheduling.update_series(
               Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false),
               %{title: "Too late"},
               actor: ctx.owner,
               tenant: ctx.guild
             )
  end

  describe "late_nights/2" do
    test "lists the nights within the late window that would move", ctx do
      [first | _] = nights(ctx)

      changeset =
        Ash.Changeset.for_update(ctx.series, :update, %{start_time: ~T[18:00:00]},
          actor: ctx.owner,
          tenant: ctx.guild
        )

      assert [%{id: id}] = Propagation.late_nights(changeset, ctx.guild)
      assert id == first.id
    end

    test "is empty when nothing moves", ctx do
      changeset =
        Ash.Changeset.for_update(ctx.series, :update, %{title: "Renamed"},
          actor: ctx.owner,
          tenant: ctx.guild
        )

      assert Propagation.late_nights(changeset, ctx.guild) == []
    end
  end
end

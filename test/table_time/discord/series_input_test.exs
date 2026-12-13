defmodule TableTime.Discord.SeriesInputTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Discord.SeriesInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.{Session, Venue}

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Berlin", late_change_window_hours: 96})
    owner = member_fixture(guild)
    venue = venue_fixture(guild)
    %{guild: guild, owner: owner, venue: venue, context: %{guild: guild, actor: owner}}
  end

  defp new_fields(ctx, fields) do
    Map.merge(
      %{
        "venue" => "id:#{ctx.venue.id}",
        "day" => "2",
        "every" => "1w",
        "title" => "Board games",
        "time" => "19:00–23:00"
      },
      fields
    )
  end

  defp create(ctx, fields \\ %{}), do: SeriesInput.create(new_fields(ctx, fields), ctx.context)

  defp reload(ctx, series), do: Ash.reload!(series, tenant: ctx.guild, authorize?: false)

  defp nights(ctx, series) do
    Session
    |> Ash.Query.filter(series_id == ^series.id)
    |> Ash.Query.sort(occurrence_date: :asc)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
  end

  describe "create/2" do
    test "starts a weekly series in the server's time zone", ctx do
      assert {:ok, series} = create(ctx)

      assert %{
               title: "Board games",
               start_time: ~T[19:00:00],
               duration_minutes: 240,
               timezone: "Europe/Berlin",
               venue_id: venue_id,
               starts_on: starts_on
             } = series

      assert venue_id == ctx.venue.id
      assert series.owner_id == ctx.owner.id
      assert starts_on == Scheduling.today("Europe/Berlin")
      assert %{frequency: :weekly, interval: 1, weekday: 2, nth: nil} = series.recurrence
      assert series.default_host_id == nil
    end

    test "every few weeks, and monthly rules", ctx do
      assert {:ok, %{recurrence: %{frequency: :weekly, interval: 3}}} =
               create(ctx, %{"every" => "3w"})

      assert {:ok, %{recurrence: %{frequency: :monthly_nth_weekday, nth: 2, weekday: 2}}} =
               create(ctx, %{"every" => "2nd"})

      assert {:ok, %{recurrence: %{frequency: :monthly_nth_weekday, nth: -1}}} =
               create(ctx, %{"every" => "last"})
    end

    test "an end after midnight is the next day", ctx do
      assert {:ok, %{duration_minutes: 300}} = create(ctx, %{"time" => "20:00–01:00"})
    end

    test "the first night, capacity, description and host", ctx do
      host = member_fixture(ctx.guild)
      first = Date.utc_today() |> Date.add(30) |> Date.to_iso8601()

      assert {:ok, series} =
               create(ctx, %{
                 "first" => first,
                 "capacity" => "6",
                 "notes" => "Bring snacks",
                 "host" => host.id
               })

      assert Date.to_iso8601(series.starts_on) == first
      assert series.capacity == 6
      assert series.description == "Bring snacks"
      assert series.default_host_id == host.id
    end

    test "an empty first night is today in the server's time zone" do
      # Between them, these two are on another date than UTC at any hour.
      for tz <- ["Pacific/Kiritimati", "Etc/GMT+12"] do
        guild = guild_fixture(%{default_timezone: tz})
        owner = member_fixture(guild)
        venue = venue_fixture(guild)

        assert {:ok, series} =
                 SeriesInput.create(
                   new_fields(%{venue: venue}, %{"first" => ""}),
                   %{guild: guild, actor: owner}
                 )

        assert series.starts_on == tz |> DateTime.now!() |> DateTime.to_date(), tz
      end
    end

    test "refuses what it can't read", ctx do
      assert {:invalid, _} = create(ctx, %{"day" => nil})

      assert {:invalid, _} =
               SeriesInput.create(Map.delete(new_fields(ctx, %{}), "every"), ctx.context)

      assert {:invalid, message} = create(ctx, %{"time" => "evening"})
      assert message =~ "19:00–23:00"
      assert {:invalid, _} = create(ctx, %{"first" => "soon"})
      assert {:invalid, _} = create(ctx, %{"capacity" => "lots"})
    end

    test "a new venue comes with the series, or not at all", ctx do
      assert {:ok, series} = create(ctx, %{"venue" => "The Attic"})

      assert Ash.get!(Venue, series.venue_id, tenant: ctx.guild, authorize?: false).name ==
               "The Attic"

      assert {:invalid, _} = create(ctx, %{"venue" => "The Cellar", "title" => " "})

      names = Venue |> Ash.read!(tenant: ctx.guild, authorize?: false) |> Enum.map(& &1.name)
      refute "The Cellar" in names
    end
  end

  describe "edit/4" do
    setup ctx do
      %{series: series_fixture(ctx.guild, ctx.owner, %{title: "Board games"})}
    end

    defp edit(ctx, fields, opts \\ []),
      do: SeriesInput.edit(ctx.series.id, fields, ctx.context, opts)

    test "a day alone keeps a monthly rule's week", ctx do
      {:ok, series} =
        Scheduling.update_series(
          ctx.series,
          %{recurrence: %{frequency: :monthly_nth_weekday, nth: 3, weekday: 1}},
          actor: ctx.owner,
          tenant: ctx.guild
        )

      assert {:ok, series} =
               SeriesInput.edit(series.id, %{"day" => "5"}, ctx.context, confirmed?: true)

      assert %{frequency: :monthly_nth_weekday, nth: 3, weekday: 5} = series.recurrence
    end

    test "what isn't given is left alone, a long interval included", ctx do
      {:ok, _} =
        Scheduling.update_series(
          ctx.series,
          %{recurrence: %{frequency: :weekly, interval: 6, weekday: 3}, capacity: 8},
          actor: ctx.owner,
          tenant: ctx.guild
        )

      assert {:ok, series} = edit(ctx, %{"title" => "Renamed"}, confirmed?: true)
      assert series.title == "Renamed"
      assert %{frequency: :weekly, interval: 6, weekday: 3} = series.recurrence
      assert series.capacity == 8
    end

    test "every alone keeps the day", ctx do
      weekday = ctx.series.recurrence.weekday
      assert {:ok, series} = edit(ctx, %{"every" => "last"}, confirmed?: true)
      assert %{frequency: :monthly_nth_weekday, nth: -1, weekday: ^weekday} = series.recurrence

      assert {:ok, series} = edit(ctx, %{"every" => "2w"}, confirmed?: true)
      assert %{frequency: :weekly, interval: 2, nth: nil} = series.recurrence
    end

    test "changes the nights from the given date on", ctx do
      [first, second | _] = nights(ctx, ctx.series)

      assert {:ok, _} =
               edit(ctx, %{
                 "title" => "New name",
                 "from" => Date.to_iso8601(second.occurrence_date)
               })

      titles = Map.new(nights(ctx, ctx.series), &{&1.occurrence_date, &1.title})
      assert titles[first.occurrence_date] == "Board games"
      assert titles[second.occurrence_date] == "New name"
    end

    test "a late change asks first", ctx do
      [first | _] = nights(ctx, ctx.series)

      assert {:confirm, {:late, [night]}} = edit(ctx, %{"time" => "20:00–23:00"})
      assert night.id == first.id
      assert reload(ctx, ctx.series).start_time == ~T[19:00:00]

      assert {:ok, %{start_time: ~T[20:00:00]}} =
               edit(ctx, %{"time" => "20:00–23:00"}, confirmed?: true)
    end

    test "moves to a new venue, asking first when that's late", ctx do
      assert {:confirm, {:late, [_ | _]}} = edit(ctx, %{"venue" => "New Pub"})

      names = Venue |> Ash.read!(tenant: ctx.guild, authorize?: false) |> Enum.map(& &1.name)
      refute "New Pub" in names

      assert {:ok, series} = edit(ctx, %{"venue" => "New Pub"}, confirmed?: true)

      assert Ash.get!(Venue, series.venue_id, tenant: ctx.guild, authorize?: false).name ==
               "New Pub"
    end

    test "the last night can be set and cleared", ctx do
      last = Date.utc_today() |> Date.add(60)

      assert {:ok, %{ends_on: ^last}} =
               edit(ctx, %{"last" => Date.to_iso8601(last)}, confirmed?: true)

      assert {:ok, %{ends_on: nil}} = edit(ctx, %{"last" => ""}, confirmed?: true)
    end

    test "only the owner and moderators may", ctx do
      other = member_fixture(ctx.guild)

      assert SeriesInput.edit(ctx.series.id, %{"title" => "Mine"}, %{
               guild: ctx.guild,
               actor: other
             }) ==
               {:refused, "You're not allowed to do that."}
    end

    test "an ended series can't be changed", ctx do
      Scheduling.end_series!(ctx.series, tenant: ctx.guild, authorize?: false)
      assert edit(ctx, %{"title" => "Back"}) == {:refused, "That series has ended."}
    end

    test "an unknown series", ctx do
      assert {:refused, _} = SeriesInput.edit("nope", %{}, ctx.context)
      assert {:refused, _} = SeriesInput.edit(Ash.UUID.generate(), %{}, ctx.context)
    end
  end
end

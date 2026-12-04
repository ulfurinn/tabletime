defmodule TableTime.Scheduling.SeriesTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Stockholm"})
    owner = member_fixture(guild)
    %{guild: guild, owner: owner}
  end

  describe "create" do
    test "makes the actor the owner and defaults to the guild's time zone", ctx do
      {:ok, series} =
        Scheduling.create_series(series_attrs(ctx.guild), actor: ctx.owner, tenant: ctx.guild)

      assert series.owner_id == ctx.owner.id
      assert series.timezone == "Europe/Stockholm"
      assert series.status == :active
      assert series.default_host_id == nil
      assert series.recurrence.frequency == :weekly
    end

    test "refuses another server's venue or a host who isn't a member", ctx do
      other = guild_fixture()
      foreign_venue = venue_fixture(other)
      outsider = member_fixture(other)
      opts = [actor: ctx.owner, tenant: ctx.guild]
      later = Date.add(Date.utc_today(), 365)

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.create_series(
                 series_attrs(ctx.guild, %{venue_id: foreign_venue.id, starts_on: later}),
                 opts
               )

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.create_series(
                 series_attrs(ctx.guild, %{default_host_id: outsider.id}),
                 opts
               )

      series = Scheduling.create_series!(series_attrs(ctx.guild, %{starts_on: later}), opts)

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.update_series(series, %{default_host_id: outsider.id}, opts)

      member = member_fixture(ctx.guild)
      assert {:ok, _} = Scheduling.update_series(series, %{default_host_id: member.id}, opts)
    end

    test "refuses an end before the start", ctx do
      attrs =
        series_attrs(ctx.guild, %{
          starts_on: ~D[2027-01-10],
          ends_on: ~D[2027-01-09]
        })

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.create_series(attrs, actor: ctx.owner, tenant: ctx.guild)
    end

    test "refuses an invalid rule", ctx do
      attrs =
        series_attrs(ctx.guild, %{recurrence: %{frequency: :monthly_nth_weekday, weekday: 2}})

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.create_series(attrs, actor: ctx.owner, tenant: ctx.guild)
    end

    test "outsiders can't create one", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.create_series(series_attrs(ctx.guild),
                 actor: user_fixture(),
                 tenant: ctx.guild
               )
    end
  end

  describe "update" do
    test "the owner and moderators can; other members can't", ctx do
      series = series_fixture(ctx.guild, ctx.owner)
      member = member_fixture(ctx.guild)
      moderator = member_fixture(ctx.guild, %{manage_events?: true})

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.update_series(series, %{title: "Mine"},
                 actor: member,
                 tenant: ctx.guild
               )

      assert {:ok, %{title: "Renamed"}} =
               Scheduling.update_series(series, %{title: "Renamed"},
                 actor: moderator,
                 tenant: ctx.guild
               )

      assert {:ok, %{title: "Again"}} =
               Scheduling.update_series(series, %{title: "Again"},
                 actor: ctx.owner,
                 tenant: ctx.guild
               )
    end
  end

  describe "status" do
    test "pause and resume round-trip; an ended series stays ended", ctx do
      series = series_fixture(ctx.guild, ctx.owner)
      opts = [actor: ctx.owner, tenant: ctx.guild]

      assert {:ok, %{status: :paused} = series} = Scheduling.pause_series(series, opts)
      assert {:ok, %{status: :active} = series} = Scheduling.resume_series(series, opts)
      assert {:ok, %{status: :ended} = series} = Scheduling.end_series(series, opts)
      assert {:error, %Ash.Error.Invalid{}} = Scheduling.resume_series(series, opts)
    end

    test "other members can't pause", ctx do
      series = series_fixture(ctx.guild, ctx.owner)

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.pause_series(series,
                 actor: member_fixture(ctx.guild),
                 tenant: ctx.guild
               )
    end
  end

  test "members can read the guild's series", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    member = member_fixture(ctx.guild)

    assert {:ok, read} = Scheduling.get_series(series.id, actor: member, tenant: ctx.guild)
    assert read.id == series.id
    assert [_] = Scheduling.list_series!(actor: member, tenant: ctx.guild)
  end
end

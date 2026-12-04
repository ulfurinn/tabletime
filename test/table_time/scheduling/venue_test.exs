defmodule TableTime.Scheduling.VenueTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  test "venues belong to the tenant guild" do
    guild = guild_fixture()
    venue = venue_fixture(guild, %{name: "Café", address: "Main St 1"})

    assert venue.guild_id == guild.id
    assert venue.address == "Main St 1"
  end

  test "a guild sees only its own venues" do
    guild = guild_fixture()
    other = guild_fixture()
    venue = venue_fixture(guild)
    _theirs = venue_fixture(other)

    assert [%{id: id}] = Scheduling.list_venues!(tenant: guild, authorize?: false)
    assert id == venue.id
  end

  test "reading without a tenant is an error" do
    venue_fixture(guild_fixture())

    assert {:error, %Ash.Error.Invalid{}} = Scheduling.list_venues(authorize?: false)
  end

  describe "merge" do
    setup do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      host = member_fixture(guild)
      duplicate = venue_fixture(guild, %{name: "Cafe"})
      keeper = venue_fixture(guild, %{name: "Café"})
      session = session_fixture(guild, host, %{venue_id: duplicate.id})

      %{
        guild: guild,
        moderator: moderator,
        host: host,
        duplicate: duplicate,
        keeper: keeper,
        session: session
      }
    end

    test "moves sessions to the kept venue and deletes the duplicate", ctx do
      assert :ok =
               Scheduling.merge_venue(ctx.duplicate, ctx.keeper.id,
                 actor: ctx.moderator,
                 tenant: ctx.guild
               )

      session = Scheduling.get_session!(ctx.session.id, tenant: ctx.guild, authorize?: false)
      assert session.venue_id == ctx.keeper.id
      assert [%{id: id}] = Scheduling.list_venues!(tenant: ctx.guild, authorize?: false)
      assert id == ctx.keeper.id
    end

    test "moves series and their nights too", ctx do
      series = series_fixture(ctx.guild, ctx.host, %{venue_id: ctx.duplicate.id})

      assert :ok =
               Scheduling.merge_venue(ctx.duplicate, ctx.keeper.id,
                 actor: ctx.moderator,
                 tenant: ctx.guild
               )

      assert Scheduling.get_series!(series.id, tenant: ctx.guild, authorize?: false).venue_id ==
               ctx.keeper.id

      for night <- Scheduling.list_series_nights!(series.id, tenant: ctx.guild, authorize?: false),
          do: assert(night.venue_id == ctx.keeper.id)
    end

    test "refuses a venue from another guild", ctx do
      foreign = venue_fixture(guild_fixture())

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.merge_venue(ctx.duplicate, foreign.id,
                 actor: ctx.moderator,
                 tenant: ctx.guild
               )
    end

    test "refuses merging into itself", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.merge_venue(ctx.duplicate, ctx.duplicate.id,
                 actor: ctx.moderator,
                 tenant: ctx.guild
               )
    end

    test "is for moderators only", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.merge_venue(ctx.duplicate, ctx.keeper.id,
                 actor: ctx.host,
                 tenant: ctx.guild
               )
    end
  end
end

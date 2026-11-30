defmodule TableTime.Scheduling.GuildTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  describe "provision" do
    test "creates a guild with defaults" do
      guild = Scheduling.provision_guild!(1001, "Meeples", authorize?: false)

      assert guild.discord_id == 1001
      assert guild.default_timezone == "Etc/UTC"
      assert guild.late_change_window_hours == 24
      assert guild.active?
      assert is_binary(guild.ics_token)
    end

    test "upserts on the Discord ID, refreshing the name and reactivating" do
      guild = Scheduling.provision_guild!(1002, "Old name", authorize?: false)
      Ash.Seed.update!(guild, %{active?: false})

      again = Scheduling.provision_guild!(1002, "New name", authorize?: false)

      assert again.id == guild.id
      assert again.name == "New name"
      assert again.active?
      assert again.ics_token == guild.ics_token
    end
  end

  describe "update_settings" do
    setup do
      %{guild: Scheduling.provision_guild!(1003, "Meeples", authorize?: false)}
    end

    test "accepts a known time zone", %{guild: guild} do
      guild =
        Scheduling.update_guild_settings!(
          guild,
          %{
            default_timezone: "Europe/Stockholm",
            late_change_window_hours: 12
          },
          authorize?: false
        )

      assert guild.default_timezone == "Europe/Stockholm"
      assert guild.late_change_window_hours == 12
    end

    test "refuses an unknown time zone", %{guild: guild} do
      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.update_guild_settings(guild, %{default_timezone: "Nowhere/Land"},
                 authorize?: false
               )
    end
  end

  describe "setup" do
    setup do
      guild = guild_fixture()
      %{guild: guild, admin: member_fixture(guild, %{manage_guild?: true})}
    end

    defp set_up(guild, actor, attrs) do
      Scheduling.setup_guild(
        guild,
        Enum.into(attrs, %{booking_channel_id: 55, default_timezone: "Europe/Stockholm"}),
        actor: actor
      )
    end

    test "sets the booking channel and the time zone", ctx do
      refute Ash.load!(ctx.guild, :set_up?, authorize?: false).set_up?
      assert {:ok, guild} = set_up(ctx.guild, ctx.admin, %{})

      assert guild.booking_channel_id == 55
      assert guild.default_timezone == "Europe/Stockholm"
      assert Ash.load!(guild, :set_up?, authorize?: false).set_up?
    end

    test "needs Manage Server", ctx do
      moderator = member_fixture(ctx.guild, %{manage_events?: true})
      assert {:error, %Ash.Error.Forbidden{}} = set_up(ctx.guild, moderator, %{})

      other_admin = member_fixture(guild_fixture(), %{manage_guild?: true})
      assert {:error, _} = set_up(ctx.guild, other_admin, %{})
    end

    test "needs a channel and a known time zone", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               set_up(ctx.guild, ctx.admin, %{booking_channel_id: nil})

      assert {:error, %Ash.Error.Invalid{}} =
               set_up(ctx.guild, ctx.admin, %{default_timezone: "Nowhere/Land"})
    end

    test "has upcoming sessions synced, in this guild only", ctx do
      mine = session_fixture(ctx.guild, ctx.admin)
      other = guild_fixture()
      theirs = session_fixture(other, member_fixture(other))

      {:ok, _} = set_up(ctx.guild, ctx.admin, %{})

      assert Ash.reload!(mine, tenant: ctx.guild, authorize?: false).sync_version ==
               mine.sync_version + 1

      assert Ash.reload!(theirs, tenant: other, authorize?: false).sync_version ==
               theirs.sync_version
    end
  end

  describe "an inactive guild" do
    setup do
      guild = guild_fixture()
      member = member_fixture(guild)
      session = session_fixture(guild, member)

      %{
        guild: Scheduling.deactivate_guild!(guild, authorize?: false),
        member: member,
        session: session
      }
    end

    test "is hidden from its members, and so are its sessions", ctx do
      assert Scheduling.list_guilds!(actor: ctx.member) == []
      assert Scheduling.list_sessions!(actor: ctx.member, tenant: ctx.guild) == []

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.join_session(ctx.session.id, actor: ctx.member, tenant: ctx.guild)
    end

    test "comes back when the bot does", ctx do
      Scheduling.provision_guild!(ctx.guild.discord_id, "Back", authorize?: false)

      assert [%{name: "Back"}] = Scheduling.list_guilds!(actor: ctx.member)
      assert [_] = Scheduling.list_sessions!(actor: ctx.member, tenant: ctx.guild)
    end
  end

  test "is found by its Discord ID" do
    guild = guild_fixture()

    assert {:ok, %{id: id}} =
             Scheduling.get_guild_by_discord_id(guild.discord_id, authorize?: false)

    assert id == guild.id
    assert {:error, _} = Scheduling.get_guild_by_discord_id(1, authorize?: false)
  end

  test "rotate_ics_token replaces the token" do
    guild = Scheduling.provision_guild!(1004, "Meeples", authorize?: false)
    rotated = Scheduling.rotate_guild_ics_token!(guild, authorize?: false)

    assert rotated.ics_token != guild.ics_token
  end
end

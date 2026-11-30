defmodule TableTime.Scheduling.GuildTest do
  use TableTime.DataCase, async: true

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

  test "rotate_ics_token replaces the token" do
    guild = Scheduling.provision_guild!(1004, "Meeples", authorize?: false)
    rotated = Scheduling.rotate_guild_ics_token!(guild, authorize?: false)

    assert rotated.ics_token != guild.ics_token
  end
end

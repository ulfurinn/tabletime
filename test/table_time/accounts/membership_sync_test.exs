defmodule TableTime.Accounts.MembershipSyncTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Accounts
  alias TableTime.Accounts.MembershipSync

  defp memberships(user) do
    user
    |> Ash.load!([guild_memberships: :guild], authorize?: false)
    |> Map.fetch!(:guild_memberships)
    |> Map.new(&{&1.guild.discord_id, &1})
  end

  test "provisions and joins only the guilds that have the bot" do
    user = user_fixture()

    stub_discord(
      user_guilds: [discord_guild(1, "With bot"), discord_guild(2, "Without bot")],
      bot_guild_ids: ["1", "3"],
      members: %{"1" => %{"nick" => "Kim", "roles" => ["77"]}}
    )

    assert :ok = MembershipSync.sync(user, "token")

    assert %{1 => membership} = memberships(user)
    assert map_size(memberships(user)) == 1
    assert membership.guild.name == "With bot"
    assert membership.nickname == "Kim"
    assert membership.roles == ["77"]
    refute membership.manage_events?
  end

  test "manage_events? comes from ownership, Administrator or Manage Events" do
    user = user_fixture()

    stub_discord(
      user_guilds: [
        discord_guild(11, "Owner", owner: true),
        discord_guild(12, "Admin", permissions: 1 <<< 3),
        discord_guild(13, "Events", permissions: 1 <<< 33),
        discord_guild(14, "Plain", permissions: 1 <<< 11)
      ],
      bot_guild_ids: ["11", "12", "13", "14"]
    )

    :ok = MembershipSync.sync(user, "token")
    m = memberships(user)

    assert m[11].manage_events?
    assert m[12].manage_events?
    assert m[13].manage_events?
    refute m[14].manage_events?
  end

  test "manage_guild? comes from ownership, Administrator or Manage Server" do
    user = user_fixture()

    stub_discord(
      user_guilds: [
        discord_guild(21, "Owner", owner: true),
        discord_guild(22, "Admin", permissions: 1 <<< 3),
        discord_guild(23, "Server", permissions: 1 <<< 5),
        discord_guild(24, "Events", permissions: 1 <<< 33)
      ],
      bot_guild_ids: ["21", "22", "23", "24"]
    )

    :ok = MembershipSync.sync(user, "token")
    m = memberships(user)

    assert m[21].manage_guild?
    assert m[22].manage_guild?
    assert m[23].manage_guild?
    refute m[24].manage_guild?
  end

  test "a failed member lookup doesn't block the sync" do
    user = user_fixture()
    stub_discord(user_guilds: [discord_guild(21, "A")], bot_guild_ids: ["21"])

    assert :ok = MembershipSync.sync(user, "token")
    assert %{21 => %{nickname: nil, roles: []}} = memberships(user)
  end

  test "drops memberships in guilds the user or the bot left" do
    user = user_fixture()
    left = guild_fixture(%{discord_id: 31})
    membership_fixture(user, left)

    stub_discord(user_guilds: [discord_guild(32, "Still here")], bot_guild_ids: ["31", "32"])
    :ok = MembershipSync.sync(user, "token")

    assert Map.keys(memberships(user)) == [32]
  end

  test "doesn't touch other users' memberships" do
    user = user_fixture()
    other = user_fixture()
    guild = guild_fixture(%{discord_id: 41})
    membership_fixture(other, guild)

    stub_discord(user_guilds: [], bot_guild_ids: ["41"])
    :ok = MembershipSync.sync(user, "token")

    assert [_] = Accounts.list_guild_memberships!(actor: other)
  end
end

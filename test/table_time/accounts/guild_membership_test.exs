defmodule TableTime.Accounts.GuildMembershipTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Accounts

  test "sync upserts per user and guild" do
    user = user_fixture()
    guild = guild_fixture()

    first = membership_fixture(user, guild, %{nickname: "A", manage_events?: false})
    second = membership_fixture(user, guild, %{nickname: "B", manage_events?: true})

    assert second.id == first.id
    assert second.nickname == "B"
    assert second.manage_events?
  end

  test "a user's guilds go through their memberships" do
    user = user_fixture()
    guild = guild_fixture()
    _other_guild = guild_fixture()
    membership_fixture(user, guild)

    assert [%{id: id}] = Ash.load!(user, :guilds, authorize?: false).guilds
    assert id == guild.id
    assert [_] = Accounts.list_guild_memberships!(authorize?: false)
  end
end

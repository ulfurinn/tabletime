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

  test "sync_profile refreshes the profile but leaves permissions alone" do
    user = user_fixture()
    guild = guild_fixture()
    membership_fixture(user, guild, %{manage_events?: true, manage_guild?: true})

    updated = sync_profile(user, guild)

    assert updated.nickname == "New"
    assert updated.roles == ["5"]
    assert updated.manage_events?
    assert updated.manage_guild?
  end

  test "sync_profile adds a member without permissions, due for a refresh" do
    membership = sync_profile(user_fixture(), guild_fixture())

    refute membership.manage_events?
    refute membership.manage_guild?
    assert DateTime.compare(membership.synced_at, ~U[2000-01-01 00:00:00Z]) == :lt
  end

  defp sync_profile(user, guild) do
    Accounts.sync_guild_membership_profile!(
      %{user_id: user.id, guild_id: guild.id, nickname: "New", roles: ["5"]},
      authorize?: false
    )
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

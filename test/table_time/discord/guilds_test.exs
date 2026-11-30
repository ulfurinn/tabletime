defmodule TableTime.Discord.GuildsTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.Guilds
  alias TableTime.Scheduling

  defp fetch(discord_id),
    do: Scheduling.get_guild_by_discord_id!(discord_id, authorize?: false)

  test "a server the bot joins is recorded, and renamed later" do
    id = unique_discord_id()

    Guilds.available(%{id: id, name: "Meeples"})
    assert %{name: "Meeples", active?: true} = fetch(id)

    Guilds.available(%{id: id, name: "Renamed"})
    assert %{name: "Renamed"} = fetch(id)
  end

  test "a server the bot is removed from becomes inactive, and comes back" do
    guild = guild_fixture()

    Guilds.removed(guild.discord_id)
    refute fetch(guild.discord_id).active?

    Guilds.available(%{id: guild.discord_id, name: guild.name})
    assert fetch(guild.discord_id).active?
  end

  test "removal from an unknown server is fine" do
    assert :ok = Guilds.removed(unique_discord_id())
  end

  test "connecting deactivates the servers the bot is no longer in" do
    here = guild_fixture()
    gone = guild_fixture()

    Guilds.ready([here.discord_id, unique_discord_id()])

    assert fetch(here.discord_id).active?
    refute fetch(gone.discord_id).active?
  end
end

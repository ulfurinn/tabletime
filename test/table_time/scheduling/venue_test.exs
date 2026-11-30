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
end

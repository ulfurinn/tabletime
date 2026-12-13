defmodule TableTime.Discord.VenueMatchTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.VenueMatch

  setup do
    guild = guild_fixture()
    %{guild: guild, venue: venue_fixture(guild, %{name: "Café Meeple", address: "Main St 1"})}
  end

  test "a venue is found by its name, whatever the case", ctx do
    assert VenueMatch.find_or_create(ctx.guild, " café meeple ").id == ctx.venue.id
  end

  test "a venue is found by its location as events show it", ctx do
    assert VenueMatch.find_or_create(ctx.guild, "Café Meeple, Main St 1").id == ctx.venue.id
  end

  test "an unknown location becomes a venue", ctx do
    venue = VenueMatch.find_or_create(ctx.guild, "Anna's place")
    assert venue.id != ctx.venue.id
    assert venue.name == "Anna's place"
    assert VenueMatch.find_or_create(ctx.guild, "anna's place").id == venue.id
  end
end

defmodule TableTimeWeb.VenueLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TableTime.Scheduling

  setup %{conn: conn} do
    guild = guild_fixture()
    %{conn: conn, guild: guild}
  end

  test "members add venues but can't edit them", %{conn: conn, guild: guild} do
    existing = venue_fixture(guild)
    {:ok, view, _html} = live(log_in_user(conn, member_fixture(guild)), ~p"/g/#{guild.id}/venues")

    refute has_element?(view, "#edit-#{existing.id}")

    view
    |> form("#venue-form", venue: %{name: "Kim's place", address: "Elm St 3"})
    |> render_submit()

    assert has_element?(view, "#venues", "Kim's place")
    assert has_element?(view, "#flash-info", "Venue added.")

    assert Enum.any?(
             Scheduling.list_venues!(tenant: guild, authorize?: false),
             &(&1.address == "Elm St 3")
           )
  end

  test "moderators edit and merge venues", %{conn: conn, guild: guild} do
    moderator = member_fixture(guild, %{manage_events?: true})
    duplicate = venue_fixture(guild, %{name: "Cafe"})
    keeper = venue_fixture(guild, %{name: "Café"})
    session = session_fixture(guild, moderator, %{venue_id: duplicate.id})

    {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/venues")

    view |> element("#edit-#{keeper.id}") |> render_click()
    view |> form("#edit-venue-form", edit_venue: %{address: "Main St 1"}) |> render_submit()
    assert has_element?(view, "#venue-#{keeper.id}", "Main St 1")

    view |> element("#merge-#{duplicate.id}") |> render_click()
    view |> form("#merge-venue-form", into_id: keeper.id) |> render_submit()

    refute has_element?(view, "#venue-#{duplicate.id}")

    assert Scheduling.get_session!(session.id, tenant: guild, authorize?: false).venue_id ==
             keeper.id
  end
end

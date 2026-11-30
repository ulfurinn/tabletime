defmodule TableTimeWeb.SettingsLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TableTime.Accounts
  alias TableTime.Scheduling

  describe "guild settings" do
    test "moderators set the time zone and late window", %{conn: conn} do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/settings")

      view
      |> form("#guild-settings-form",
        guild: %{default_timezone: "Europe/Stockholm", late_change_window_hours: "12"}
      )
      |> render_submit()

      guild = Scheduling.get_guild!(guild.id, authorize?: false)
      assert guild.default_timezone == "Europe/Stockholm"
      assert guild.late_change_window_hours == 12
    end

    test "other members are turned away", %{conn: conn} do
      guild = guild_fixture()

      assert {:error, {:live_redirect, %{to: to}}} =
               live(log_in_user(conn, member_fixture(guild)), ~p"/g/#{guild.id}/settings")

      assert to == ~p"/g/#{guild.id}"
    end
  end

  describe "user settings" do
    test "sets a personal time zone and shows the feed link", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/me")

      assert has_element?(view, "#feed-url", "/ics/u/#{user.ics_token}.ics")

      view |> form("#user-settings-form", user: %{timezone: "Asia/Tokyo"}) |> render_submit()
      assert Accounts.get_user!(user.id, actor: user).timezone == "Asia/Tokyo"
    end

    test "replacing the feed link changes the token", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/me")

      view |> element("#rotate-feed") |> render_click()

      new_token = Accounts.get_user!(user.id, actor: user).ics_token
      assert new_token != user.ics_token
      assert has_element?(view, "#feed-url", new_token)
    end
  end
end

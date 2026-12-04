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

    test "moderators set how many nights of a series are on Discord, and when to nudge", %{
      conn: conn
    } do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/settings")

      view
      |> form("#guild-settings-form",
        guild: %{series_discord_lookahead: "3", nudge_days_before: "5"}
      )
      |> render_submit()

      guild = Scheduling.get_guild!(guild.id, authorize?: false)
      assert guild.series_discord_lookahead == 3
      assert guild.nudge_days_before == 5
    end

    test "moderators replace the server's feed link", %{conn: conn} do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/settings")
      assert has_element?(view, "#server-feed-url", "/ics/g/#{guild.ics_token}.ics")

      view |> element("#rotate-server-feed[data-confirm]") |> render_click()

      new_token = Scheduling.get_guild!(guild.id, authorize?: false).ics_token
      assert new_token != guild.ics_token
      assert has_element?(view, "#server-feed-url", "/ics/g/#{new_token}.ics")
      assert build_conn() |> get("/ics/g/#{guild.ics_token}.ics") |> response(404)
      assert build_conn() |> get("/ics/g/#{new_token}.ics") |> response(200)
    end

    test "replacing the link keeps unsaved settings", %{conn: conn} do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/settings")

      view
      |> form("#guild-settings-form", guild: %{late_change_window_hours: "12"})
      |> render_change()

      view |> element("#rotate-server-feed") |> render_click()

      assert has_element?(view, ~s(#guild_late_change_window_hours[value="12"]))
    end

    test "saving settings after replacing the link keeps the new one", %{conn: conn} do
      guild = guild_fixture()
      moderator = member_fixture(guild, %{manage_events?: true})
      {:ok, view, _html} = live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/settings")

      view |> element("#rotate-server-feed") |> render_click()

      view
      |> form("#guild-settings-form", guild: %{late_change_window_hours: "12"})
      |> render_submit()

      saved = Scheduling.get_guild!(guild.id, authorize?: false)
      assert saved.late_change_window_hours == 12
      assert saved.ics_token != guild.ics_token
      assert has_element?(view, "#server-feed-url", saved.ics_token)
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

    test "offers the feed link for calendar apps too", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/me")

      assert has_element?(
               view,
               ~s(a#feed-webcal[href^="webcal://"][href$="/ics/u/#{user.ics_token}.ics"])
             )

      assert has_element?(view, "#calendar-feed", "for Proton / Outlook web")
      assert has_element?(view, "#calendar-feed", "?interested=1")
    end

    test "replacing the feed link changes the token", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in_user(conn, user), ~p"/me")

      view |> element("#rotate-feed[data-confirm]") |> render_click()

      new_token = Accounts.get_user!(user.id, actor: user).ics_token
      assert new_token != user.ics_token
      assert has_element?(view, "#feed-url", new_token)
    end
  end
end

defmodule TableTimeWeb.SeriesLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TableTime.Scheduling

  setup %{conn: conn} do
    guild = guild_fixture(%{name: "Meeples", default_timezone: "Europe/Stockholm"})
    user = member_fixture(guild)
    %{conn: log_in_user(conn, user), guild: guild, user: user}
  end

  defp nights(guild, series) do
    Scheduling.list_series_nights!(series.id, tenant: guild, authorize?: false)
  end

  defp local_time(session) do
    session.starts_at |> DateTime.shift_zone!(session.timezone) |> DateTime.to_time()
  end

  describe "index" do
    test "lists the series and offers a new one", %{conn: conn, guild: guild, user: user} do
      series = series_fixture(guild, user, %{title: "Tuesday games"})

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series")

      assert has_element?(view, "#series-list #series-#{series.id}", "Tuesday games")
      assert has_element?(view, "#new-series")
    end
  end

  describe "form" do
    setup %{guild: guild} do
      %{venue: venue_fixture(guild, %{name: "Café"})}
    end

    test "starts a new series on today in the server's zone", %{conn: conn, guild: guild} do
      zone = zone_off_utc_date()
      Scheduling.update_guild_settings!(guild, %{default_timezone: zone}, authorize?: false)

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/new")

      today = zone |> Scheduling.today() |> Date.to_iso8601()

      assert has_element?(
               view,
               ~s(#series-form input[name="series[starts_on]"][value="#{today}"])
             )
    end

    test "creates a series and shows its nights", %{
      conn: conn,
      guild: guild,
      user: user,
      venue: venue
    } do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/new")

      view
      |> form("#series-form", series: %{recurrence: %{frequency: "monthly_nth_weekday"}})
      |> render_change()

      assert has_element?(view, "#series-form select[name='series[recurrence][nth]']")

      assert {:error, {:live_redirect, %{to: to}}} =
               view
               |> form("#series-form",
                 series: %{
                   title: "Weekly Azul",
                   venue_id: venue.id,
                   recurrence: %{frequency: "weekly", weekday: "3"},
                   starts_on: Date.to_iso8601(Scheduling.today("Europe/Stockholm")),
                   start_time: "19:00",
                   end_time: "01:00",
                   planned_games_text: "Azul\nCatan"
                 }
               )
               |> render_submit()

      [series] = Scheduling.list_series!(tenant: guild, authorize?: false)
      assert to == ~p"/g/#{guild.id}/series/#{series.id}"
      assert series.owner_id == user.id
      assert series.timezone == "Europe/Stockholm"
      assert series.duration_minutes == 6 * 60
      assert series.planned_games == ["Azul", "Catan"]
      assert series.default_host_id == nil

      {:ok, view, _html} = live(conn, to)
      assert has_element?(view, "#series", "Every Wednesday")
      count = nights(guild, series) |> length()
      assert count in 8..9

      for night <- nights(guild, series),
          do: assert(has_element?(view, "#series-nights a[href$='/sessions/#{night.id}']"))
    end

    test "editing from a night changes that night and later ones only", %{
      conn: conn,
      guild: guild,
      user: user
    } do
      series = series_fixture(guild, user)
      [first, second, third | _] = nights(guild, series)

      {:ok, view, _html} =
        live(
          conn,
          ~p"/g/#{guild.id}/series/#{series.id}/edit?from=#{Date.to_iso8601(third.occurrence_date)}"
        )

      assert {:error, {:live_redirect, _}} =
               view
               |> form("#series-form", series: %{start_time: "20:00", end_time: "23:30"})
               |> render_submit()

      times = guild |> nights(series) |> Enum.map(&{&1.id, local_time(&1)}) |> Map.new()
      assert times[first.id] == ~T[19:00:00]
      assert times[second.id] == ~T[19:00:00]
      assert times[third.id] == ~T[20:00:00]
    end

    test "warns about nights it would change late", %{conn: conn, user: user} do
      guild = guild_fixture(%{late_change_window_hours: 7 * 24})
      membership_fixture(user, guild)
      series = series_fixture(guild, user)
      Scheduling.join_session!(hd(nights(guild, series)).id, actor: user, tenant: guild)

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/#{series.id}/edit")
      refute has_element?(view, "#late-nights")

      view |> form("#series-form", series: %{title: "Renamed"}) |> render_change()
      refute has_element?(view, "#late-nights")

      view |> form("#series-form", series: %{start_time: "20:00"}) |> render_change()
      assert has_element?(view, "#late-nights li")
    end

    test "a host who has left stays selected", %{conn: conn, guild: guild, user: user} do
      host = member_fixture(guild)
      series = series_fixture(guild, user, %{default_host_id: host.id})

      TableTime.Accounts.GuildMembership
      |> Ash.read!(authorize?: false)
      |> Enum.filter(&(&1.user_id == host.id))
      |> Enum.each(&Ash.destroy!(&1, authorize?: false))

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/#{series.id}/edit")

      assert has_element?(
               view,
               "#series-form select[name='series[default_host_id]'] option[selected][value='#{host.id}']"
             )
    end

    test "other members can't open the edit form", %{conn: conn, guild: guild} do
      series = series_fixture(guild, member_fixture(guild))

      assert {:error, {:live_redirect, %{flash: %{"error" => _}}}} =
               live(conn, ~p"/g/#{guild.id}/series/#{series.id}/edit")
    end
  end

  describe "show" do
    test "the owner can pause and resume", %{conn: conn, guild: guild, user: user} do
      series = series_fixture(guild, user)
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/#{series.id}")

      view |> element("#pause-series") |> render_click()
      assert has_element?(view, "#series-status", "Paused")
      assert has_element?(view, "#resume-series")

      view |> element("#resume-series") |> render_click()
      assert has_element?(view, "#series-status", "Active")
    end

    test "ending asks first", %{conn: conn, guild: guild, user: user} do
      series = series_fixture(guild, user)
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/#{series.id}")

      view |> element("#end-series") |> render_click()
      view |> element("#confirm-end-button") |> render_click()

      assert has_element?(view, "#series-status", "Ended")
      refute has_element?(view, "#resume-series")
    end

    test "other members see no controls", %{conn: conn, guild: guild} do
      series = series_fixture(guild, member_fixture(guild))
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/series/#{series.id}")

      assert has_element?(view, "#series")
      refute has_element?(view, "#pause-series")
      refute has_element?(view, "#edit-series")
    end
  end

  test "a night of a series links to editing it and the nights after", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    series = series_fixture(guild, user)
    [_, night | _] = nights(guild, series)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{night.id}")

    assert has_element?(
             view,
             "#edit-series-from[href='/g/#{guild.id}/series/#{series.id}/edit?from=#{Date.to_iso8601(night.occurrence_date)}']"
           )

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{night.id}/edit")
    assert has_element?(view, "#edit-series-from")
  end
end

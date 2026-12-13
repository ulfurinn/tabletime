defmodule TableTimeWeb.SessionPollLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TableTime.Scheduling

  setup %{conn: conn} do
    guild = guild_fixture(%{name: "Meeples", default_timezone: "Europe/Stockholm"})
    user = member_fixture(guild, %{username: "viewer"})
    %{conn: log_in_user(conn, user), guild: guild, user: user}
  end

  defp days(offsets), do: Enum.map(offsets, &Date.add(Date.utc_today(), &1))

  defp undecided_fixture(guild, organiser, offsets \\ [3, 4]) do
    Scheduling.book_undecided!(
      %{
        title: "Vote night",
        venue_id: venue_fixture(guild).id,
        dates: days(offsets),
        start_time: ~T[19:00:00],
        end_time: ~T[23:00:00]
      },
      actor: organiser,
      tenant: guild,
      authorize?: false
    )
  end

  defp open_poll(guild, session),
    do: Scheduling.get_open_poll!(session.id, tenant: guild, authorize?: false)

  test "books an undecided session", %{conn: conn, guild: guild} do
    venue = venue_fixture(guild)
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")
    assert has_element?(view, "#new-poll")

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new-poll")
    view |> element("#add-day") |> render_click()
    assert has_element?(view, "#poll-form input[type=date]#poll_dates_2")

    [d1, d2, d3] = days([3, 5, 6])

    assert {:error, {:live_redirect, %{to: to}}} =
             view
             |> form("#poll-form",
               poll: %{
                 title: "Undecided night",
                 venue_id: venue.id,
                 dates: [Date.to_iso8601(d1), Date.to_iso8601(d2), Date.to_iso8601(d3)],
                 start_time: "19:00",
                 end_time: "23:00"
               }
             )
             |> render_submit()

    {:ok, view, _html} = live(conn, to)
    assert has_element?(view, "#date-poll")
    assert has_element?(view, "#session", "Day to be decided")
    assert has_element?(view, "#date-poll", Calendar.strftime(d2, "%a %-d %b"))
  end

  test "a day is removed from the form", %{conn: conn, guild: guild} do
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new-poll")

    view |> element("#add-day") |> render_click()
    view |> element("#remove-day-1") |> render_click()

    assert has_element?(view, "#poll_dates_1")
    refute has_element?(view, "#poll_dates_2")
  end

  test "the form shows the domain's refusals", %{conn: conn, guild: guild} do
    venue = venue_fixture(guild)
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new-poll")
    [d1] = days([3])

    view
    |> form("#poll-form",
      poll: %{
        title: "Too few",
        venue_id: venue.id,
        dates: [Date.to_iso8601(d1), ""],
        start_time: "19:00",
        end_time: "23:00"
      }
    )
    |> render_submit()

    assert has_element?(view, "#poll-days-errors", "must be 2 to 10 days")
  end

  test "opens a poll on a session", %{conn: conn, guild: guild, user: user} do
    session = session_fixture(guild, user)
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
    refute has_element?(view, "#date-poll")

    {:ok, view, _html} =
      view |> element("#open-poll") |> render_click() |> follow_redirect(conn)

    [d1, d2] = days([3, 4])

    {:ok, view, _html} =
      view
      |> form("#poll-form",
        poll: %{dates: [Date.to_iso8601(d1), Date.to_iso8601(d2)], closes_at_local: ""}
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    assert has_element?(view, "#date-poll")
    assert has_element?(view, "#flash-info", "Poll opened.")
    refute has_element?(view, "#open-poll")
    assert has_element?(view, "#edit-session")
  end

  test "the deadline is read in the session's time zone", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = session_fixture(guild, user)
    [d1, d2] = days([3, 4])
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/poll")

    view
    |> form("#poll-form",
      poll: %{
        dates: [Date.to_iso8601(d1), Date.to_iso8601(d2)],
        closes_at_local: "#{Date.to_iso8601(d2)}T12:00"
      }
    )
    |> render_submit()

    assert has_element?(
             view,
             "#closes-at-field .field-error",
             "must be no later than the first day"
           )

    view
    |> form("#poll-form",
      poll: %{
        dates: [Date.to_iso8601(d1), Date.to_iso8601(d2)],
        closes_at_local: "#{Date.to_iso8601(d1)}T12:00"
      }
    )
    |> render_submit()

    expected =
      d1 |> NaiveDateTime.new!(~T[12:00:00]) |> DateTime.from_naive!("Europe/Stockholm")

    assert DateTime.compare(open_poll(guild, session).closes_at, expected) == :eq
  end

  test "only an organiser opens a poll", %{conn: conn, guild: guild} do
    session = session_fixture(guild, member_fixture(guild))

    assert {:error, {:live_redirect, %{flash: %{"error" => _}}}} =
             live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/poll")
  end

  test "a member votes and the count updates", %{conn: conn, guild: guild} do
    session = undecided_fixture(guild, member_fixture(guild))
    [option | _] = open_poll(guild, session).options

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
    assert has_element?(view, "#poll-option-#{option.id}", "0 votes")

    view |> element("#vote-#{option.id}") |> render_click()
    assert has_element?(view, "#poll-option-#{option.id}", "1 vote")
    assert has_element?(view, "#poll-option-#{option.id}", "viewer")
    assert has_element?(view, "#vote-#{option.id}[aria-pressed=true]")

    view |> element("#vote-#{option.id}") |> render_click()
    assert has_element?(view, "#poll-option-#{option.id}", "0 votes")
    assert has_element?(view, "#vote-#{option.id}[aria-pressed=false]")
  end

  test "votes made elsewhere show up live", %{conn: conn, guild: guild} do
    session = undecided_fixture(guild, member_fixture(guild))
    [option | _] = open_poll(guild, session).options
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    Scheduling.toggle_day_vote!(option.id, actor: member_fixture(guild), tenant: guild)

    assert has_element?(view, "#poll-option-#{option.id}", "1 vote")
  end

  test "the organiser decides on a day", %{conn: conn, guild: guild, user: user} do
    session = undecided_fixture(guild, user)
    [_, option] = open_poll(guild, session).options
    Scheduling.toggle_day_vote!(option.id, actor: user, tenant: guild)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
    refute has_element?(view, "#cancel-poll")

    view |> element("#decide-#{option.id}") |> render_click()

    refute has_element?(view, "#date-poll")
    assert has_element?(view, "#going", "viewer")
    assert has_element?(view, "#leave-#{session.id}")

    assert has_element?(
             view,
             "#flash-info",
             "Decided on #{Calendar.strftime(option.date, "%a %-d %b")}."
           )

    refute has_element?(view, "#session", "Day to be decided")
  end

  test "the organiser cancels a poll on a session with a day", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = session_fixture(guild, user)
    date_poll_fixture(guild, user, session, days([3, 4]))

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
    view |> element("#cancel-poll") |> render_click()

    refute has_element?(view, "#date-poll")
    assert has_element?(view, "#flash-info", "Poll cancelled.")
    assert has_element?(view, "#open-poll")
  end

  test "a session is renamed while its day is being voted on", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = session_fixture(guild, user)
    date_poll_fixture(guild, user, session, days([3, 4]))

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    {:ok, view, _html} =
      view |> element("#edit-session") |> render_click() |> follow_redirect(conn)

    {:ok, view, _html} =
      view
      |> form("#session-form", session: %{title: "Renamed"})
      |> render_submit()
      |> follow_redirect(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    assert has_element?(view, "#session", "Renamed")
    assert has_element?(view, "#date-poll")
  end

  test "moving a session while its day is being voted on is refused under Starts", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = session_fixture(guild, user)
    date_poll_fixture(guild, user, session, days([3, 4]))

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/edit")

    view
    |> form("#session-form",
      session: %{starts_at_local: "#{Date.add(Date.utc_today(), 9)}T18:00"}
    )
    |> render_submit()

    assert has_element?(
             view,
             "#session-form .field-error",
             ~r/^\s*can't change while the day is being voted on\s*$/
           )
  end

  test "a day's index from the client is checked", %{conn: conn, guild: guild} do
    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new-poll")
    view |> element("#add-day") |> render_click()

    render_click(view, "remove_day", %{"index" => "nope"})

    assert has_element?(view, "#poll_dates_2")
  end

  test "members don't see decide or cancel", %{conn: conn, guild: guild} do
    organiser = member_fixture(guild)
    session = session_fixture(guild, organiser)
    date_poll_fixture(guild, organiser, session, days([3, 4]))
    [option | _] = open_poll(guild, session).options

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    assert has_element?(view, "#date-poll")
    assert has_element?(view, "#vote-#{option.id}")
    refute has_element?(view, "#decide-#{option.id}")
    refute has_element?(view, "#cancel-poll")
    refute has_element?(view, "#open-poll")
  end

  test "a tentative session has no Join", %{conn: conn, guild: guild} do
    session = undecided_fixture(guild, member_fixture(guild))

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
    refute has_element?(view, "#join-#{session.id}")
    assert has_element?(view, "#session", "Day to be decided")

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")
    refute has_element?(view, "#join-#{session.id}")
    assert has_element?(view, "#sessions-#{session.id}", "Day to be decided")
  end

  defp abandon(guild, session) do
    open_poll(guild, session)
    |> Ash.Changeset.for_update(:abandon, %{}, tenant: guild, authorize?: false)
    |> Ash.update!()
  end

  @tag :capture_log
  test "a tentative session whose poll ended undecided is voted on again", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = undecided_fixture(guild, user)
    abandon(guild, session)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    assert has_element?(view, "#session", "No day was decided")
    refute has_element?(view, "#date-poll")
    refute has_element?(view, "#join-#{session.id}")
    assert has_element?(view, "#cancel-session")

    {:ok, view, _html} =
      view |> element("#open-poll") |> render_click() |> follow_redirect(conn)

    [d1, d2] = days([5, 6])

    {:ok, view, _html} =
      view
      |> form("#poll-form",
        poll: %{dates: [Date.to_iso8601(d1), Date.to_iso8601(d2)], closes_at_local: ""}
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    assert has_element?(view, "#date-poll")
    assert has_element?(view, "#session", "Day to be decided")
  end

  @tag :capture_log
  test "a tentative session whose poll ended undecided is given a day by an edit", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = undecided_fixture(guild, user)
    abandon(guild, session)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    {:ok, view, _html} =
      view |> element("#edit-session") |> render_click() |> follow_redirect(conn)

    day = Date.add(Date.utc_today(), 5)

    {:ok, view, _html} =
      view
      |> form("#session-form",
        session: %{starts_at_local: "#{day}T19:00", ends_at_local: "#{day}T23:00"}
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    refute has_element?(view, "#session", "No day was decided")
    assert has_element?(view, "#join-#{session.id}")
    refute Ash.reload!(session, authorize?: false).tentative?
  end

  @tag :capture_log
  test "renaming a tentative session whose poll ended undecided doesn't book it", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = undecided_fixture(guild, user)
    abandon(guild, session)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/edit")

    assert has_element?(view, "#undecided-day-note")

    {:ok, _view, _html} =
      view
      |> form("#session-form", session: %{title: "Renamed"})
      |> render_submit()
      |> follow_redirect(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    reloaded = Ash.reload!(session, authorize?: false)
    assert reloaded.title == "Renamed"
    assert reloaded.tentative?
  end

  test "a tentative session can't be edited while its day is being voted on", %{
    conn: conn,
    guild: guild,
    user: user
  } do
    session = undecided_fixture(guild, user)

    {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

    refute has_element?(view, "#edit-session")
  end
end

defmodule TableTimeWeb.SessionLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias TableTime.Scheduling

  setup %{conn: conn} do
    guild = guild_fixture(%{name: "Meeples", default_timezone: "Europe/Stockholm"})
    user = member_fixture(guild)
    %{conn: log_in_user(conn, user), guild: guild, user: user}
  end

  describe "index" do
    test "lists the guild's upcoming sessions", %{conn: conn, guild: guild} do
      session = session_fixture(guild, member_fixture(guild), %{title: "Catan night"})

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      assert has_element?(view, "#sessions-#{session.id}", "Catan night")
      assert has_element?(view, "#new-session")
    end

    test "a member of two servers sees only each server's sessions", %{
      conn: conn,
      guild: guild,
      user: user
    } do
      other = guild_fixture(%{name: "Dice"})
      membership_fixture(user, other)
      ours = session_fixture(guild, user, %{title: "Here"})
      theirs = session_fixture(other, user, %{title: "There"})

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")
      assert has_element?(view, "#sessions-#{ours.id}")
      refute has_element?(view, "#sessions-#{theirs.id}")
      assert has_element?(view, "#guild-switcher a[href='/g/#{other.id}']")

      {:ok, view, _html} = live(conn, ~p"/g/#{other.id}")
      assert has_element?(view, "#sessions-#{theirs.id}")
      refute has_element?(view, "#sessions-#{ours.id}")
    end

    test "a guild the user isn't in sends them home", %{conn: conn} do
      stranger = guild_fixture()

      assert {:error, {:redirect, %{to: "/", flash: %{"error" => _}}}} =
               live(conn, ~p"/g/#{stranger.id}")
    end

    test "the server switcher offers to add another server", %{conn: conn, guild: guild} do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      assert has_element?(
               view,
               ~s(#guild-switcher a#add-server[href^="https://discord.com/oauth2/authorize?"][href*="client_id=test-client-id"])
             )
    end

    test "every member gets the server's feed link", %{conn: conn, guild: guild} do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      assert has_element?(view, "#server-feed #server-feed-url", "/ics/g/#{guild.ics_token}.ics")

      assert has_element?(
               view,
               ~s(a#server-feed-webcal[href^="webcal://"][href$="/ics/g/#{guild.ics_token}.ics"])
             )
    end

    test "an open page shows the server's new feed link", %{conn: conn, guild: guild} do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      new = Scheduling.rotate_guild_ics_token!(guild, authorize?: false)

      assert has_element?(view, "#server-feed-url", "/ics/g/#{new.ics_token}.ics")
      refute has_element?(view, "#server-feed-url", guild.ics_token)
    end

    test "the feed section keeps open while the page updates", %{conn: conn, guild: guild} do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      assert has_element?(
               view,
               ~s(details#server-feed[phx-mounted*="ignore_attrs"][phx-mounted*="open"])
             )
    end

    test "signed-out visitors go to sign in", %{guild: guild} do
      assert {:error, {:redirect, %{to: "/sign-in"}}} = live(build_conn(), ~p"/g/#{guild.id}")
    end

    test "join and leave", %{conn: conn, guild: guild} do
      session = session_fixture(guild, member_fixture(guild), %{capacity: 4})
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      view |> element("#join-#{session.id}") |> render_click()
      assert has_element?(view, "#sessions-#{session.id}", "1/4 going")
      assert has_element?(view, "#leave-#{session.id}")

      view |> element("#leave-#{session.id}") |> render_click()
      assert has_element?(view, "#sessions-#{session.id}", "0/4 going")
      assert has_element?(view, "#join-#{session.id}")
    end

    test "a full session can't be joined", %{conn: conn, guild: guild} do
      session = session_fixture(guild, member_fixture(guild), %{capacity: 1})
      Scheduling.join_session!(session.id, actor: member_fixture(guild), tenant: guild)

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      refute has_element?(view, "#join-#{session.id}")
      assert has_element?(view, "#sessions-#{session.id}", "Full")
    end

    test "changes made elsewhere show up live", %{conn: conn, guild: guild} do
      host = member_fixture(guild)
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")

      session = session_fixture(guild, host, %{title: "Fresh"})
      assert render(view) =~ "Fresh"

      Scheduling.join_session!(session.id, actor: member_fixture(guild), tenant: guild)
      assert has_element?(view, "#sessions-#{session.id}", "1 going")

      Scheduling.cancel_session!(session, actor: host, tenant: guild)
      refute has_element?(view, "#sessions-#{session.id}")
    end

    test "times show in the session's zone, or the viewer's own", %{
      conn: conn,
      guild: guild,
      user: user
    } do
      session_fixture(guild, user, %{
        starts_at_local: ~N[2030-01-15 19:00:00],
        ends_at_local: ~N[2030-01-15 23:00:00]
      })

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")
      assert render(view) =~ "Tue 15 Jan 2030, 19:00–23:00"

      TableTime.Accounts.set_user_timezone!(user, "Europe/London", actor: user)
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}")
      assert render(view) =~ "Tue 15 Jan 2030, 18:00–22:00 (Europe/London)"
    end
  end

  describe "show" do
    test "a member takes a night nobody hosts", %{conn: conn, guild: guild, user: user} do
      series = series_fixture(guild, member_fixture(guild))

      [night | _] =
        Scheduling.list_upcoming_sessions!(tenant: guild, authorize?: false)
        |> Enum.filter(&(&1.series_id == series.id))

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{night.id}")

      assert has_element?(view, "#session", "needs a host")
      view |> element("#claim-host") |> render_click()

      assert Scheduling.get_session!(night.id, tenant: guild, authorize?: false).host_id ==
               user.id

      refute has_element?(view, "#claim-host")
    end

    test "shows details and who's going", %{conn: conn, guild: guild} do
      goer = member_fixture(guild, %{username: "goer"})

      session =
        session_fixture(guild, member_fixture(guild), %{planned_games: ["Catan", "Azul"]})

      Scheduling.join_session!(session.id, actor: goer, tenant: guild)

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

      assert has_element?(view, "#planned-games", "Azul")
      assert has_element?(view, "#going", "goer")
      refute has_element?(view, "#edit-session")
    end

    test "the host cancels after confirming", %{conn: conn, guild: guild, user: user} do
      session = session_fixture(guild, user)
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")

      view |> element("#cancel-session") |> render_click()
      assert has_element?(view, "#confirm-cancel")
      refute has_element?(view, "#late-warning")

      assert {:error, {:live_redirect, _}} =
               view |> element("#confirm-cancel-button") |> render_click()

      assert Scheduling.get_session!(session.id, tenant: guild, authorize?: false).status ==
               :cancelled
    end

    test "cancelling close to the start warns about calendars", %{
      conn: conn,
      guild: guild,
      user: user
    } do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      soon = now |> DateTime.from_naive!("Etc/UTC") |> DateTime.shift_zone!("Europe/Stockholm")
      soon = DateTime.to_naive(soon)

      session =
        session_fixture(guild, user, %{
          starts_at_local: NaiveDateTime.add(soon, 3 * 3600),
          ends_at_local: NaiveDateTime.add(soon, 6 * 3600)
        })

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}")
      view |> element("#cancel-session") |> render_click()

      assert has_element?(view, "#late-warning")
    end

    test "moderators can edit others' sessions", %{conn: conn, guild: guild} do
      moderator = member_fixture(guild, %{manage_events?: true})
      session = session_fixture(guild, member_fixture(guild))

      {:ok, view, _html} =
        live(log_in_user(conn, moderator), ~p"/g/#{guild.id}/sessions/#{session.id}")

      assert has_element?(view, "#edit-session")
    end
  end

  describe "form" do
    setup %{guild: guild} do
      %{venue: venue_fixture(guild, %{name: "Café"})}
    end

    test "books a session in the guild's time zone", %{
      conn: conn,
      guild: guild,
      user: user,
      venue: venue
    } do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new")

      assert {:error, {:live_redirect, %{to: to}}} =
               view
               |> form("#session-form",
                 session: %{
                   title: "Azul evening",
                   venue_id: venue.id,
                   starts_at_local: "2030-01-15T19:00",
                   ends_at_local: "2030-01-15T23:00",
                   capacity: "5",
                   planned_games_text: "Azul\n\n Catan \n"
                 }
               )
               |> render_submit()

      [session] = Scheduling.list_sessions!(tenant: guild, authorize?: false)
      assert to == ~p"/g/#{guild.id}/sessions/#{session.id}"
      assert session.host_id == user.id
      assert session.timezone == "Europe/Stockholm"
      assert session.starts_at == ~U[2030-01-15 18:00:00Z]
      assert session.capacity == 5
      assert session.planned_games == ["Azul", "Catan"]
    end

    test "shows validation errors", %{conn: conn, guild: guild, venue: venue} do
      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/new")

      html =
        view
        |> form("#session-form",
          session: %{
            title: "Backwards",
            venue_id: venue.id,
            starts_at_local: "2030-01-15T19:00",
            ends_at_local: "2030-01-15T18:00"
          }
        )
        |> render_submit()

      assert html =~ "must be after the start"
      assert Scheduling.list_sessions!(tenant: guild, authorize?: false) == []
    end

    test "editing the time close to the start warns before saving", %{
      conn: conn,
      guild: guild,
      user: user
    } do
      now = DateTime.utc_now() |> DateTime.shift_zone!("Europe/Stockholm") |> DateTime.to_naive()
      now = NaiveDateTime.truncate(now, :second)

      session =
        session_fixture(guild, user, %{
          starts_at_local: NaiveDateTime.add(now, 3 * 3600),
          ends_at_local: NaiveDateTime.add(now, 6 * 3600)
        })

      {:ok, view, _html} = live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/edit")
      refute has_element?(view, "#late-warning")

      view |> form("#session-form", session: %{title: "Renamed"}) |> render_change()
      refute has_element?(view, "#late-warning")

      later =
        now |> NaiveDateTime.add(4 * 3600) |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)

      view |> form("#session-form", session: %{starts_at_local: later}) |> render_change()
      assert has_element?(view, "#late-warning")
    end

    test "other members can't open the edit form", %{conn: conn, guild: guild} do
      session = session_fixture(guild, member_fixture(guild))

      assert {:error, {:live_redirect, %{flash: %{"error" => _}}}} =
               live(conn, ~p"/g/#{guild.id}/sessions/#{session.id}/edit")
    end
  end
end

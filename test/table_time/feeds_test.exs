defmodule TableTime.FeedsTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures
  import TableTime.ICSChecker

  alias TableTime.Accounts
  alias TableTime.Accounts.GuildMembership
  alias TableTime.Feeds
  alias TableTime.Scheduling
  alias TableTime.TimeTravel

  setup do
    guild = guild_fixture(%{name: "Games"})
    host = member_fixture(guild)
    %{guild: guild, host: host, opts: [tenant: guild, authorize?: false]}
  end

  defp server_feed(guild) do
    assert {:ok, body} = Feeds.guild(guild.ics_token)
    assert_valid_ics(body).events
  end

  defp own_feed(user, opts \\ %{}) do
    assert {:ok, body} =
             Feeds.user(user.ics_token, Enum.into(opts, %{guild: nil, interested?: false}))

    assert_valid_ics(body).events
  end

  defp uid(session), do: "#{session.id}@tabletime"
  defp uids(sessions) when is_list(sessions), do: sessions |> Enum.map(&uid/1) |> Enum.sort()
  defp event_uids(events), do: events |> Enum.map(& &1.uid) |> Enum.sort()

  defp leave_server(user, guild) do
    GuildMembership
    |> Ash.read!(authorize?: false)
    |> Enum.filter(&(&1.user_id == user.id and &1.guild_id == guild.id))
    |> Enum.each(&Ash.destroy!(&1, authorize?: false))
  end

  defp cancelled_ago(ctx, hours) do
    session = session_fixture(ctx.guild, ctx.host)
    Scheduling.cancel_session!(session, ctx.opts)
    at = DateTime.utc_now() |> DateTime.add(-hours, :hour) |> DateTime.truncate(:second)
    TimeTravel.set(session, cancelled_at: at)
    session
  end

  defp book_undecided(ctx) do
    {:ok, session} =
      Scheduling.book_undecided(
        %{
          title: "Game night",
          venue_id: venue_fixture(ctx.guild).id,
          dates: [Date.add(Date.utc_today(), 5), Date.add(Date.utc_today(), 6)],
          start_time: ~T[18:00:00],
          end_time: ~T[23:00:00]
        },
        actor: ctx.host,
        tenant: ctx.guild
      )

    session
  end

  describe "a session whose day is to be voted on" do
    test "a tentative session isn't in the feeds", ctx do
      book_undecided(ctx)
      assert server_feed(ctx.guild) == []
      assert own_feed(ctx.host) == []
    end

    test "a session with an open poll says the day is to be decided", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      before = Ash.get!(Scheduling.Session, session.id, ctx.opts)

      date_poll_fixture(ctx.guild, ctx.host, session, [
        Date.add(Date.utc_today(), 5),
        Date.add(Date.utc_today(), 6)
      ])

      assert [event] = server_feed(ctx.guild)
      assert event.summary == "Game night (day to be decided)"
      assert event.sequence > before.calendar_sequence
      assert [%{summary: "Game night (day to be decided)"}] = own_feed(ctx.host)
    end

    test "deciding brings a tentative session into the feeds", ctx do
      session = book_undecided(ctx)
      poll = Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)
      assert server_feed(ctx.guild) == []

      option = poll |> Ash.load!(:options, ctx.opts) |> Map.fetch!(:options) |> List.first()

      Scheduling.decide_date_poll!(poll, %{option_id: option.id},
        actor: ctx.host,
        tenant: ctx.guild
      )

      assert [event] = server_feed(ctx.guild)
      assert event.uid == uid(session)
      assert event.summary == "Game night"
      assert [_] = own_feed(ctx.host)
    end
  end

  describe "a server's feed" do
    test "has upcoming, recent and cancelled sessions, of this server only", ctx do
      upcoming = session_fixture(ctx.guild, ctx.host)
      recent = session_fixture(ctx.guild, ctx.host)
      TimeTravel.ended(recent, 29)
      old = session_fixture(ctx.guild, ctx.host)
      TimeTravel.ended(old, 31)
      cancelled = session_fixture(ctx.guild, ctx.host)
      Scheduling.cancel_session!(cancelled, ctx.opts)
      other = guild_fixture()
      session_fixture(other, member_fixture(other))

      events = server_feed(ctx.guild)

      assert event_uids(events) == uids([upcoming, recent, cancelled])
      statuses = Map.new(events, &{&1.uid, &1.status})
      assert statuses[uid(cancelled)] == :cancelled
      assert statuses[uid(upcoming)] == :confirmed
    end

    test "drops a session 48 hours after it was cancelled", ctx do
      kept = cancelled_ago(ctx, 47)
      cancelled_ago(ctx, 48)
      assert [%{status: :cancelled} = event] = server_feed(ctx.guild)
      assert event.uid == uid(kept)
    end

    test "a completed session is confirmed", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      Scheduling.complete_session!(session, ctx.opts)
      assert [%{status: :confirmed}] = server_feed(ctx.guild)
    end

    test "is named after the server, and its titles aren't", ctx do
      session_fixture(ctx.guild, ctx.host, %{title: "Friday"})
      assert {:ok, body} = Feeds.guild(ctx.guild.ics_token)
      assert body =~ "X-WR-CALNAME:Games\r\n"
      assert [%{summary: "Friday"}] = server_feed(ctx.guild)
    end

    test "may be empty", ctx do
      assert server_feed(ctx.guild) == []
    end

    test "is gone when the bot leaves or the link is replaced", ctx do
      rotated = Scheduling.rotate_guild_ics_token!(ctx.guild, authorize?: false)
      assert Feeds.guild(ctx.guild.ics_token) == :error
      assert {:ok, _} = Feeds.guild(rotated.ics_token)

      Scheduling.deactivate_guild!(rotated, authorize?: false)
      assert Feeds.guild(rotated.ics_token) == :error
    end
  end

  test "links that don't exist", ctx do
    for token <- ["", "nope", String.duplicate("a", 43), "a\0b", ctx.guild.id, <<255>>] do
      assert Feeds.guild(token) == :error
      assert Feeds.user(token, %{guild: nil, interested?: false}) == :error
    end

    assert Feeds.guild(ctx.host.ics_token) == :error
    assert Feeds.user(ctx.guild.ics_token, %{guild: nil, interested?: false}) == :error
  end

  describe "a user's feed" do
    test "has what they host and go to, in all their servers", ctx do
      other = guild_fixture(%{name: "Club"})
      membership_fixture(ctx.host, other)
      hosting = session_fixture(ctx.guild, ctx.host)
      theirs = session_fixture(other, member_fixture(other))
      going = session_fixture(other, member_fixture(other))
      Scheduling.join_session!(going.id, actor: ctx.host, tenant: other)

      assert event_uids(own_feed(ctx.host)) == uids([hosting, going])
      refute uid(theirs) in event_uids(own_feed(ctx.host))
    end

    test "has what they're interested in only if asked", ctx do
      user = member_fixture(ctx.guild)
      session = session_fixture(ctx.guild, ctx.host)
      Scheduling.mark_interested!(session.id, actor: user, tenant: ctx.guild)

      assert own_feed(user) == []
      assert event_uids(own_feed(user, %{interested?: true})) == uids([session])
    end

    test "lists a session once, however they're part of it", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      Scheduling.join_session!(session.id, actor: ctx.host, tenant: ctx.guild)
      Scheduling.mark_interested!(session.id, actor: ctx.host, tenant: ctx.guild)
      assert event_uids(own_feed(ctx.host, %{interested?: true})) == uids([session])
    end

    test "keeps cancelled and recent sessions, not old ones", ctx do
      cancelled = session_fixture(ctx.guild, ctx.host)
      Scheduling.cancel_session!(cancelled, ctx.opts)
      old = session_fixture(ctx.guild, ctx.host)
      TimeTravel.ended(old, 31)
      assert [%{status: :cancelled}] = own_feed(ctx.host)
    end

    test "drops a session 48 hours after it was cancelled", ctx do
      kept = cancelled_ago(ctx, 47)
      cancelled_ago(ctx, 48)
      assert [%{status: :cancelled} = event] = own_feed(ctx.host)
      assert event.uid == uid(kept)
    end

    test "loses a server they left", ctx do
      session_fixture(ctx.guild, ctx.host)
      leave_server(ctx.host, ctx.guild)
      assert own_feed(ctx.host) == []
      assert own_feed(ctx.host, %{guild: ctx.guild.id}) == []
    end

    test "survives losing a server while it's read", ctx do
      other = guild_fixture(%{name: "Club"})
      membership_fixture(ctx.host, other)
      session_fixture(ctx.guild, ctx.host)
      kept = session_fixture(other, ctx.host)

      # Right after their servers were listed.
      test = self()

      :telemetry.attach(
        {__MODULE__, test},
        [:table_time, :repo, :query],
        fn _, _, %{source: source}, _ ->
          if self() == test and source == "guilds" and Process.put(:left, true) == nil do
            :telemetry.detach({__MODULE__, test})
            leave_server(ctx.host, ctx.guild)
          end
        end,
        nil
      )

      assert event_uids(own_feed(ctx.host)) == uids([kept])
      assert Process.get(:left)
    end

    test "loses a server the bot left", ctx do
      session_fixture(ctx.guild, ctx.host)
      Scheduling.deactivate_guild!(ctx.guild, authorize?: false)
      assert own_feed(ctx.host) == []
    end

    test "can be one server's", ctx do
      other = guild_fixture(%{name: "Club"})
      membership_fixture(ctx.host, other)
      here = session_fixture(ctx.guild, ctx.host)
      session_fixture(other, ctx.host)

      assert event_uids(own_feed(ctx.host, %{guild: ctx.guild.id})) == uids([here])
      assert own_feed(ctx.host, %{guild: guild_fixture().id}) == []
      assert own_feed(ctx.host, %{guild: "nonsense"}) == []
    end

    test "has the server in its titles if there are several", ctx do
      session_fixture(ctx.guild, ctx.host, %{title: "Friday"})
      assert [%{summary: "Friday"}] = own_feed(ctx.host)

      membership_fixture(ctx.host, guild_fixture(%{name: "Club"}))
      assert [%{summary: "Friday (Games)"}] = own_feed(ctx.host)
      assert [%{summary: "Friday"}] = own_feed(ctx.host, %{guild: ctx.guild.id})
    end

    test "has a name", ctx do
      assert {:ok, body} = Feeds.user(ctx.host.ics_token, %{guild: nil, interested?: false})
      assert body =~ "X-WR-CALNAME:Table Time\r\n"

      assert {:ok, body} =
               Feeds.user(ctx.host.ics_token, %{guild: ctx.guild.id, interested?: false})

      assert body =~ "X-WR-CALNAME:Table Time: Games\r\n"
    end

    test "is gone when the link is replaced", ctx do
      Accounts.rotate_user_ics_token!(ctx.host, actor: ctx.host)
      assert Feeds.user(ctx.host.ics_token, %{guild: nil, interested?: false}) == :error
    end
  end

  describe "an event" do
    test "says what, where and when", ctx do
      venue = venue_fixture(ctx.guild, %{name: "Café", address: "Main St 1, Uppsala"})

      session =
        session_fixture(ctx.guild, ctx.host, %{
          venue_id: venue.id,
          description: "Bring snacks",
          planned_games: ["Azul", "Catan"]
        })

      assert [event] = server_feed(ctx.guild)
      link = TableTimeWeb.Endpoint.url() <> "/g/#{ctx.guild.id}/sessions/#{session.id}"

      assert event.summary == "Game night"
      assert event.location == "Café, Main St 1, Uppsala"
      assert event.url == link
      assert DateTime.compare(event.dtstart, session.starts_at) == :eq
      assert DateTime.compare(event.dtend, session.ends_at) == :eq

      assert event.description ==
               "Bring snacks\n\nPlanned games: Azul, Catan\n\n#{link}\n" <>
                 "Last-minute changes are announced on Discord"
    end

    test "does without what's missing", ctx do
      venue = venue_fixture(ctx.guild, %{name: "Café", address: nil})
      session_fixture(ctx.guild, ctx.host, %{venue_id: venue.id})

      assert [event] = server_feed(ctx.guild)
      assert event.location == "Café"
      assert String.starts_with?(event.description, "http")
    end

    test "stays the same event when edited and cancelled", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      assert [%{sequence: sequence, uid: uid}] = server_feed(ctx.guild)
      assert sequence in [0, nil]

      session = Scheduling.update_session!(session, %{title: "New"}, ctx.opts)
      assert [%{sequence: 1, uid: ^uid, summary: "New"}] = server_feed(ctx.guild)

      Scheduling.cancel_session!(session, ctx.opts)
      assert [%{sequence: 2, uid: ^uid, status: :cancelled}] = server_feed(ctx.guild)
    end
  end

  # A missing feed is a 404, which calendars may take for good.
  test "a database that doesn't answer isn't a missing feed", ctx do
    read = fn read ->
      # A process of its own has no connection here, and gets an error.
      {pid, ref} =
        spawn_monitor(fn ->
          exit(
            try do
              {:shutdown, read.()}
            rescue
              _ -> {:shutdown, :raised}
            end
          )
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {:shutdown, result}}, 1000
      result
    end

    assert read.(fn -> Feeds.guild(ctx.guild.ics_token) end) == :raised

    assert read.(fn -> Feeds.user(ctx.host.ics_token, %{guild: nil, interested?: false}) end) ==
             :raised
  end

  test "reading again gives the same text", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    before = Feeds.guild(ctx.guild.ics_token)
    Scheduling.join_session!(session.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)
    assert Feeds.guild(ctx.guild.ics_token) == before
  end
end

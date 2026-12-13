defmodule TableTime.Discord.PollCommandsTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Scheduling

  setup do
    stub_rest(fn _, _, _ -> {200, %{"id" => "500"}} end)
    guild = set_up_guild_fixture(%{default_timezone: "Europe/Stockholm"})
    host = member_fixture(guild)
    venue = venue_fixture(guild)

    %{
      guild: guild,
      host: host,
      venue: venue,
      member: member_of(host),
      stranger: member_of(member_fixture(guild))
    }
  end

  defp run(ctx, sub, options, member \\ nil),
    do: interact(command(ctx.guild, ["tabletime", "poll", sub], options, member || ctx.member))

  defp offset(days), do: Date.utc_today() |> Date.add(days)
  defp iso(days), do: Date.to_iso8601(offset(days))

  defp sessions(ctx), do: Scheduling.list_sessions!(tenant: ctx.guild, authorize?: false)

  defp poll_of(ctx, session),
    do: Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)

  defp new_poll(ctx) do
    run(ctx, "new", %{
      "venue" => "id:#{ctx.venue.id}",
      "title" => "Game night",
      "days" => "#{iso(9)}, #{iso(5)}",
      "time" => "19:00-23:00"
    })

    [session] = sessions(ctx)
    session
  end

  test "poll new books a tentative session", ctx do
    response =
      run(ctx, "new", %{
        "venue" => "id:#{ctx.venue.id}",
        "title" => "Game night",
        "days" => "#{iso(9)}, #{iso(5)}",
        "time" => "19:00-23:00",
        "capacity" => "4"
      })

    assert text(response) == "Poll opened."
    assert [session] = sessions(ctx)
    assert session.tentative?
    assert session.capacity == 4
    assert session.host_id == ctx.host.id
    assert Enum.map(poll_of(ctx, session).options, & &1.date) == [offset(5), offset(9)]
  end

  test "poll new says what couldn't be read", ctx do
    response =
      run(ctx, "new", %{
        "venue" => "id:#{ctx.venue.id}",
        "title" => "Game night",
        "days" => "tue, nonsense",
        "time" => "19:00-23:00"
      })

    assert text(response) =~ "I couldn't read that date"
    assert sessions(ctx) == []
  end

  test "poll session opens a poll", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{title: "Plain night"})

    response = run(ctx, "session", %{"session" => session.id, "days" => "#{iso(5)}, #{iso(6)}"})

    assert text(response) == "Poll opened."
    assert length(poll_of(ctx, session).options) == 2
  end

  test "poll session by a member who can't edit the session is refused", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    options = %{"session" => session.id, "days" => "#{iso(5)}, #{iso(6)}"}

    assert text(run(ctx, "session", options, ctx.stranger)) == "You're not allowed to do that."

    assert {:error, _} =
             Scheduling.get_open_poll(session.id, tenant: ctx.guild, authorize?: false)
  end

  test "poll cancel keeps the session", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    date_poll_fixture(ctx.guild, ctx.host, session, [offset(5), offset(6)])

    assert text(run(ctx, "cancel", %{"session" => session.id})) == "Poll cancelled."
    assert {:error, _} = Scheduling.get_open_poll(session.id, tenant: ctx.guild, actor: ctx.host)
    assert Ash.reload!(session, tenant: ctx.guild, authorize?: false).status == :scheduled
  end

  describe "with a poll" do
    setup ctx do
      session = new_poll(ctx)
      %{session: session, poll: poll_of(ctx, session)}
    end

    defp vote(ctx, option, user) do
      Scheduling.toggle_day_vote!(option.id, actor: user, tenant: ctx.guild)
    end

    test "poll close with a day decides on it", ctx do
      late = List.last(ctx.poll.options)
      day = Calendar.strftime(late.date, "%a %-d %b")

      response =
        run(ctx, "close", %{"session" => ctx.session.id, "day" => late.id})

      assert text(response) == "Decided on #{day}."

      session =
        Ash.reload!(ctx.session, load: [:day_pending?], tenant: ctx.guild, authorize?: false)

      refute session.day_pending?
      refute session.tentative?

      assert DateTime.to_date(DateTime.shift_zone!(session.starts_at, "Europe/Stockholm")) ==
               late.date
    end

    test "poll close without a day uses the votes", ctx do
      late = List.last(ctx.poll.options)
      vote(ctx, late, ctx.host)

      response = run(ctx, "close", %{"session" => ctx.session.id})

      assert text(response) == "Decided on #{Calendar.strftime(late.date, "%a %-d %b")}."
    end

    test "poll close with a day that isn't one of the poll's is refused", ctx do
      response = run(ctx, "close", %{"session" => ctx.session.id, "day" => "nope"})

      assert text(response) == "Pick a day from the list."
      assert %{} = poll_of(ctx, ctx.session)
    end

    test "poll cancel refuses a tentative session's poll", ctx do
      response = run(ctx, "cancel", %{"session" => ctx.session.id})

      assert text(response) == "Pick a day or cancel the session."
      assert %{} = poll_of(ctx, ctx.session)
    end

    test "a member who can't edit is refused", ctx do
      options = %{"session" => ctx.session.id}

      assert text(run(ctx, "close", options, ctx.stranger)) == "You're not allowed to do that."
      assert text(run(ctx, "cancel", options, ctx.stranger)) == "You're not allowed to do that."
      assert %{} = poll_of(ctx, ctx.session)
    end

    test "a session without a poll says so", ctx do
      other = session_fixture(ctx.guild, ctx.host)

      assert text(run(ctx, "close", %{"session" => other.id})) == "That session has no open poll."
    end

    test "sessions lists an undecided session as day to be decided", ctx do
      list = text(interact(command(ctx.guild, ["tabletime", "sessions"], %{}, ctx.member)))
      # A tentative session isn't posted to Discord, but the host still sees it listed.
      assert list =~ "day to be decided"
      refute list =~ "<t:"
    end

    test "suggestions follow whether a poll is open", ctx do
      plain = session_fixture(ctx.guild, ctx.host, %{title: "Plain night"})

      suggest = fn sub, focused ->
        path = ["tabletime", "poll", sub]
        interact(autocomplete(ctx.guild, path, focused, ctx.member))
      end

      polled = choices(suggest.("close", {"session", ""}))
      assert [%{"value" => id, "name" => "day to be decided · Game night"}] = polled
      assert id == ctx.session.id
      assert choices(suggest.("cancel", {"session", ""})) == polled
      assert [%{"value" => value}] = choices(suggest.("session", {"session", ""}))
      assert value == plain.id

      [early, late] = ctx.poll.options
      vote(ctx, late, ctx.host)

      path = ["tabletime", "poll", "close"]
      focused = {"day", ""}

      response =
        interact(%{
          autocomplete(ctx.guild, path, focused, ctx.member)
          | options: %{"session" => ctx.session.id, "day" => ""}
        })

      assert [
               %{"value" => early_id, "name" => early_name},
               %{"value" => late_id, "name" => late_name}
             ] = choices(response)

      assert early_id == early.id
      assert early_name == "#{Calendar.strftime(early.date, "%a %-d %b")} · 0 votes"
      assert late_id == late.id
      assert late_name =~ "· 1 vote"
    end
  end
end

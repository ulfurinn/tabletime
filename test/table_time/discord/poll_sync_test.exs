defmodule TableTime.Discord.PollSyncTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Discord.PollSync
  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling
  alias TableTime.Scheduling.DatePoll

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700, default_timezone: "Europe/Stockholm"})
    host = member_fixture(guild)
    %{guild: guild, host: host, venue: venue_fixture(guild, %{name: "Game Café"})}
  end

  # A Discord where everything works: events are numbered 500, session
  # messages (which have an embed) 600, poll messages 800.
  defp discord_works do
    stub_rest(fn
      :post, ["guilds", _, "scheduled-events"], _ -> {200, %{"id" => "500"}}
      :post, ["channels", _, "messages"], %{"embeds" => _} -> {200, %{"id" => "600"}}
      :post, ["channels", _, "messages"], _ -> {200, %{"id" => "800"}}
      :patch, _, _ -> {200, %{}}
    end)
  end

  defp days(offsets), do: Enum.map(offsets, &Date.add(Date.utc_today(), &1))

  defp label(date, count), do: "#{Calendar.strftime(date, "%a %-d %b")} · #{count}"

  defp book_undecided(ctx) do
    Scheduling.book_undecided!(
      %{
        title: "Game night",
        venue_id: ctx.venue.id,
        dates: days([5, 6, 9]),
        start_time: ~T[18:00:00],
        end_time: ~T[23:00:00]
      },
      actor: ctx.host,
      tenant: ctx.guild
    )
  end

  defp poll(ctx, session),
    do: Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)

  defp reload(ctx, poll), do: Ash.get!(DatePoll, poll.id, tenant: ctx.guild, authorize?: false)

  defp run(ctx, poll), do: PollSync.run(poll.id, ctx.guild.id)

  defp synced(ctx, poll) do
    discord_works()
    assert :ok = run(ctx, poll)
    flush()
    poll
  end

  defp flush do
    receive do
      {:discord, _, _, _} -> flush()
    after
      0 -> :ok
    end
  end

  defp buttons(message) do
    for row <- message["components"], button <- row["components"] do
      {button["label"], button["custom_id"]}
    end
  end

  test "an open poll is posted with a button per day", ctx do
    poll = ctx |> book_undecided() |> then(&poll(ctx, &1))
    discord_works()

    AshOban.Test.schedule_and_run_triggers({DatePoll, :sync_discord})

    assert_received {:discord, :post, ["channels", "700", "messages"], message}
    refute Map.has_key?(message, "message_reference")

    assert buttons(message) ==
             Enum.map(poll.options, &{label(&1.date, 0), "vote:#{&1.id}"})

    assert message["content"] =~ "Game night"
    assert message["content"] =~ "Game Café"
    assert message["content"] =~ "Day to be decided"
    assert message["content"] =~ "<t:#{DateTime.to_unix(poll.closes_at)}:R>"
    assert message["allowed_mentions"] == %{"parse" => []}

    poll = reload(ctx, poll)
    assert poll.discord_message_id == 800
    assert poll.discord_channel_id == 700
    assert poll.discord_synced_version == poll.sync_version
  end

  test "buttons come five to a row", ctx do
    session =
      session_fixture(ctx.guild, ctx.host, %{
        starts_at_local: local_in(20, 18),
        ends_at_local: local_in(20, 23)
      })

    poll = date_poll_fixture(ctx.guild, ctx.host, session, days(1..7))
    discord_works()

    assert :ok = run(ctx, poll)

    assert_received {:discord, :post, ["channels", "700", "messages"], message}
    assert Enum.map(message["components"], &length(&1["components"])) == [5, 2]
  end

  test "a vote edits the message's counts", ctx do
    poll = synced(ctx, ctx |> book_undecided() |> then(&poll(ctx, &1)))
    [first | _] = poll.options

    Scheduling.toggle_day_vote!(first.id, actor: ctx.host, tenant: ctx.guild)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert {label(first.date, 1), "vote:#{first.id}"} in buttons(message)
    refute_received {:discord, :post, _, _}
  end

  test "an up-to-date poll isn't sent again", ctx do
    poll = synced(ctx, ctx |> book_undecided() |> then(&poll(ctx, &1)))

    assert :ok = run(ctx, poll)
    refute_received {:discord, _, _, _}
  end

  test "a poll on a posted session replies to its message", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    discord_works()
    assert :ok = SessionSync.run(session.id, ctx.guild.id)
    flush()

    poll = date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6]))
    assert :ok = run(ctx, poll)

    assert_received {:discord, :post, ["channels", "700", "messages"],
                     %{"message_reference" => %{"message_id" => "600"}}}
  end

  test "renaming the session edits the poll message", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))

    Scheduling.update_session!(session, %{title: "Renamed"}, actor: ctx.host, tenant: ctx.guild)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "Renamed"
  end

  test "moving the session to another venue edits the poll message", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))
    bar = venue_fixture(ctx.guild, %{name: "The Bar"})

    Scheduling.update_session!(session, %{venue_id: bar.id}, actor: ctx.host, tenant: ctx.guild)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "The Bar"
  end

  test "renaming the venue edits the poll message", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))

    Scheduling.update_venue!(ctx.venue, %{name: "Café Two"}, tenant: ctx.guild, authorize?: false)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "Café Two"
  end

  test "merging the venue into another edits the poll message", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))
    keeper = venue_fixture(ctx.guild, %{name: "The Keeper"})

    Scheduling.merge_venue!(ctx.venue, keeper.id, tenant: ctx.guild, authorize?: false)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "The Keeper"
  end

  test "other edits to the session leave the poll message alone", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))

    Scheduling.update_session!(session, %{description: "Bring snacks"},
      actor: ctx.host,
      tenant: ctx.guild
    )

    assert :ok = run(ctx, poll)
    refute_received {:discord, _, _, _}
  end

  test "a decided poll loses its buttons", ctx do
    poll = synced(ctx, ctx |> book_undecided() |> then(&poll(ctx, &1)))
    [_, second | _] = poll.options

    Scheduling.decide_date_poll!(poll, %{option_id: second.id},
      actor: ctx.host,
      tenant: ctx.guild
    )

    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["components"] == []
    assert message["content"] =~ "<t:#{DateTime.to_unix(second.starts_at)}:F>"
    refute message["content"] =~ "Day to be decided"
  end

  test "a cancelled poll says so and loses its buttons", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    poll = synced(ctx, date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6])))

    Scheduling.cancel_date_poll!(poll, actor: ctx.host, tenant: ctx.guild)
    assert :ok = run(ctx, poll)

    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["components"] == []
    assert message["content"] =~ "Cancelled"
  end

  test "a poll closed before it was posted isn't posted", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    poll = date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6]))
    Scheduling.cancel_date_poll!(poll, actor: ctx.host, tenant: ctx.guild)
    discord_works()

    assert :ok = run(ctx, poll)
    refute_received {:discord, _, _, _}

    poll = reload(ctx, poll)
    assert poll.discord_synced_version == poll.sync_version
  end

  test "a rate limit snoozes", ctx do
    poll = ctx |> book_undecided() |> then(&poll(ctx, &1))
    stub_rest(fn _, _, _ -> {429, %{"retry_after" => 3}} end)

    assert {:snooze, 3} = run(ctx, poll)
    refute reload(ctx, poll).discord_synced_version == poll.sync_version
  end

  @tag :capture_log
  test "a refusal isn't retried", ctx do
    poll = ctx |> book_undecided() |> then(&poll(ctx, &1))
    stub_rest(fn _, _, _ -> {403, %{"code" => 50_001, "message" => "Missing Access"}} end)

    assert :ok = run(ctx, poll)
    poll = reload(ctx, poll)
    assert poll.discord_synced_version == poll.sync_version
  end

  test "opening a poll and voting run the trigger at once", ctx do
    poll = ctx |> book_undecided() |> then(&poll(ctx, &1))
    assert [_] = jobs(poll)

    Repo.delete_all(Oban.Job)
    Scheduling.toggle_day_vote!(hd(poll.options).id, actor: ctx.host, tenant: ctx.guild)
    assert [_] = jobs(poll)
  end

  defp jobs(poll) do
    import Ecto.Query

    Repo.all(from j in Oban.Job, where: j.queue == "discord")
    |> Enum.filter(&(&1.args["primary_key"]["id"] == poll.id))
  end

  test "a tentative session gets no event or message until it's decided", ctx do
    session = book_undecided(ctx)
    poll = synced(ctx, poll(ctx, session))

    assert :ok = SessionSync.run(session.id, ctx.guild.id)
    refute_received {:discord, _, _, _}

    [first | _] = poll.options
    Scheduling.decide_date_poll!(poll, %{option_id: first.id}, actor: ctx.host, tenant: ctx.guild)
    assert :ok = SessionSync.run(session.id, ctx.guild.id)

    assert_received {:discord, :post, ["guilds", _, "scheduled-events"],
                     %{"name" => "Game night"}}

    assert_received {:discord, :post, ["channels", "700", "messages"],
                     %{"embeds" => [%{"title" => "Game night"}]}}
  end
end

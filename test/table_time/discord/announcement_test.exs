defmodule TableTime.Discord.AnnouncementTest do
  use TableTime.DataCase, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Discord.Announcement
  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    host = member_fixture(guild)

    session =
      session_fixture(guild, host, %{
        starts_at_local: hours_from_now(6),
        ends_at_local: hours_from_now(9)
      })

    going = member_fixture(guild)
    interested = member_fixture(guild)
    Scheduling.join_session!(session.id, actor: going, tenant: guild)
    Scheduling.mark_interested!(session.id, actor: interested, tenant: guild)

    ctx = %{guild: guild, host: host, session: session, going: going, interested: interested}
    discord_works()
    sync(ctx)
    assert thread_posts() == []
    assert [_session_message] = posts("700")
    ctx
  end

  defp hours_from_now(hours),
    do:
      NaiveDateTime.utc_now()
      |> NaiveDateTime.add(hours, :hour)
      |> NaiveDateTime.truncate(:second)

  defp discord_works do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["guilds" | _], _ -> {200, %{"id" => "500"}}
      :post, ["channels", "700", "messages", "600", "threads"], _ -> {201, %{"id" => "600"}}
      :post, ["channels", _, "messages"], _ -> {200, %{"id" => "600"}}
      :patch, _, _ -> {200, %{}}
    end)
  end

  defp sync(ctx), do: assert(:ok = SessionSync.run(ctx.session.id, ctx.guild.id))

  defp edit(ctx, attrs) do
    ctx
    |> reload()
    |> Scheduling.update_session!(attrs, actor: ctx.host, tenant: ctx.guild, authorize?: false)
  end

  defp move(ctx, hours) do
    edit(ctx, %{
      starts_at_local: hours_from_now(hours),
      ends_at_local: hours_from_now(hours + 3)
    })
  end

  defp reload(ctx),
    do: Scheduling.get_session!(ctx.session.id, tenant: ctx.guild, authorize?: false)

  # Messages posted in the thread, whose ID is the session message's.
  defp thread_posts, do: posts("600")

  defp posts(channel) do
    receive do
      {:discord, :post, ["channels", ^channel, "messages"], message} ->
        [message | posts(channel)]
    after
      0 -> []
    end
  end

  test "a late move tells everyone going and interested, in the thread", ctx do
    moved = move(ctx, 8)
    sync(ctx)

    assert_received {:discord, :post, ["channels", "700", "messages", "600", "threads"],
                     %{"name" => "Game night"}}

    assert [message] = thread_posts()
    assert message["content"] =~ "<t:#{DateTime.to_unix(moved.starts_at)}:F>"
    assert message["content"] =~ "<t:#{DateTime.to_unix(ctx.session.starts_at)}:F>"
    assert message["content"] =~ "<@#{ctx.going.discord_id}>"
    assert message["content"] =~ "<@#{ctx.interested.discord_id}>"

    assert message["allowed_mentions"] == %{
             "users" => Enum.sort(["#{ctx.going.discord_id}", "#{ctx.interested.discord_id}"])
           }

    assert message["enforce_nonce"]
    refute reload(ctx).late_announcement_pending?
  end

  test "a rename right after the move doesn't lose it", ctx do
    move(ctx, 8)
    edit(ctx, %{title: "Renamed"})
    sync(ctx)

    assert [_] = thread_posts()
  end

  test "a join afterwards doesn't repeat it", ctx do
    move(ctx, 8)
    sync(ctx)
    assert [_] = thread_posts()

    Scheduling.join_session!(ctx.session.id, actor: ctx.host, tenant: ctx.guild)
    sync(ctx)
    assert thread_posts() == []
  end

  test "moved and moved back pings nobody", ctx do
    starts = DateTime.to_naive(ctx.session.starts_at)
    ends = DateTime.to_naive(ctx.session.ends_at)
    move(ctx, 8)
    edit(ctx, %{starts_at_local: starts, ends_at_local: ends})
    sync(ctx)

    assert thread_posts() == []
    refute reload(ctx).late_announcement_pending?
  end

  test "a burst of late changes is one message", ctx do
    move(ctx, 8)
    move(ctx, 10)
    venue = venue_fixture(ctx.guild, %{name: "Elsewhere"})
    last = edit(ctx, %{venue_id: venue.id})
    sync(ctx)

    assert [%{"content" => content}] = thread_posts()
    assert content =~ "<t:#{DateTime.to_unix(last.starts_at)}:F>"
    assert content =~ "Elsewhere"
    assert content =~ "Game café"
  end

  test "a change on a record loaded before the last one was announced is announced too", ctx do
    moved = move(ctx, 8)
    assert moved.late_announcement_pending?
    sync(ctx)
    assert [_] = thread_posts()

    Scheduling.cancel_session!(moved, tenant: ctx.guild, authorize?: false)
    sync(ctx)
    assert [_] = thread_posts()
  end

  test "a late cancellation is announced, once", ctx do
    Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
    sync(ctx)
    assert [%{"content" => content}] = thread_posts()
    assert content =~ "cancelled"

    [participant] = Scheduling.list_participants!(tenant: ctx.guild, authorize?: false)
    Scheduling.leave_session!(participant, tenant: ctx.guild, authorize?: false)
    sync(ctx)
    assert thread_posts() == []
  end

  test "a change that isn't late pings nobody, and isn't brought up later", ctx do
    Scheduling.update_guild_settings!(ctx.guild, %{late_change_window_hours: 0},
      authorize?: false
    )

    move(ctx, 8)
    sync(ctx)
    assert thread_posts() == []

    Scheduling.update_guild_settings!(ctx.guild, %{late_change_window_hours: 24},
      authorize?: false
    )

    venue = venue_fixture(ctx.guild, %{name: "Elsewhere"})
    edit(ctx, %{venue_id: venue.id})
    sync(ctx)

    assert [%{"content" => content}] = thread_posts()
    assert content =~ "Elsewhere"
    refute content =~ "time"
  end

  describe "the host, who isn't going" do
    # Not among the people the other tests expect.
    defp late_move(ctx, actor) do
      ctx
      |> reload()
      |> Scheduling.update_session!(
        %{starts_at_local: hours_from_now(8), ends_at_local: hours_from_now(11)},
        actor: actor,
        tenant: ctx.guild,
        authorize?: false
      )
    end

    defp host_mentioned?(ctx) do
      assert [message] = thread_posts()
      to_string(ctx.host.discord_id) in message["allowed_mentions"]["users"]
    end

    test "is told of a moderator's change", ctx do
      late_move(ctx, member_fixture(ctx.guild, %{manage_events?: true}))
      sync(ctx)
      assert host_mentioned?(ctx)
    end

    test "is told of a cancellation nobody is known for", ctx do
      Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
      sync(ctx)
      assert host_mentioned?(ctx)
    end

    test "isn't told of their own change", ctx do
      late_move(ctx, ctx.host)
      sync(ctx)
      refute host_mentioned?(ctx)
    end

    test "is told when their own change follows someone else's", ctx do
      late_move(ctx, member_fixture(ctx.guild, %{manage_events?: true}))
      ctx |> reload() |> Scheduling.cancel_session!(actor: ctx.host, tenant: ctx.guild)
      sync(ctx)
      assert host_mentioned?(ctx)
    end

    test "isn't told of their own change after hearing of someone else's", ctx do
      late_move(ctx, member_fixture(ctx.guild, %{manage_events?: true}))
      sync(ctx)
      assert host_mentioned?(ctx)

      ctx |> reload() |> Scheduling.cancel_session!(actor: ctx.host, tenant: ctx.guild)
      sync(ctx)
      refute host_mentioned?(ctx)
    end

    test "is told even if nobody is going", ctx do
      for participant <- Scheduling.list_participants!(tenant: ctx.guild, authorize?: false),
          do: Scheduling.leave_session!(participant, tenant: ctx.guild, authorize?: false)

      for interest <- Scheduling.list_interests!(tenant: ctx.guild, authorize?: false),
          do: Scheduling.unmark_interested!(interest, tenant: ctx.guild, authorize?: false)

      late_move(ctx, member_fixture(ctx.guild, %{manage_events?: true}))
      sync(ctx)
      assert host_mentioned?(ctx)
    end
  end

  test "someone both going and interested is mentioned once", ctx do
    Scheduling.mark_interested!(ctx.session.id, actor: ctx.going, tenant: ctx.guild)
    move(ctx, 8)
    sync(ctx)

    assert [%{"allowed_mentions" => %{"users" => [_, _]}}] = thread_posts()
  end

  test "with nobody to tell, nothing is posted", ctx do
    for participant <- Scheduling.list_participants!(tenant: ctx.guild, authorize?: false),
        do: Scheduling.leave_session!(participant, tenant: ctx.guild, authorize?: false)

    for interest <- Scheduling.list_interests!(tenant: ctx.guild, authorize?: false),
        do: Scheduling.unmark_interested!(interest, tenant: ctx.guild, authorize?: false)

    move(ctx, 8)
    sync(ctx)

    assert thread_posts() == []
    refute reload(ctx).late_announcement_pending?
  end

  test "an existing thread is used again", ctx do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["channels", _, "messages", _, "threads"], _ -> {400, %{"code" => 160_004}}
      :post, ["channels", _, "messages"], _ -> {200, %{"id" => "900"}}
      :patch, _, _ -> {200, %{}}
    end)

    move(ctx, 8)
    sync(ctx)
    assert [_] = thread_posts()
  end

  test "a lost connection leaves it pending, and the retry tells people", ctx do
    move(ctx, 8)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, _, _ -> {500, %{}}
      :patch, _, _ -> {200, %{}}
    end)

    assert {:error, _} = SessionSync.run(ctx.session.id, ctx.guild.id)
    assert reload(ctx).late_announcement_pending?

    discord_works()
    sync(ctx)
    assert [_ | _] = thread_posts()
    refute reload(ctx).late_announcement_pending?
  end

  test "without access to threads, people are told in the channel", ctx do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["channels", _, "messages", _, "threads"], _ -> {403, %{"code" => 50_013}}
      :post, ["channels", "700", "messages"], _ -> {200, %{"id" => "900"}}
      :patch, _, _ -> {200, %{}}
    end)

    move(ctx, 8)
    capture_log(fn -> sync(ctx) end)

    assert [%{"message_reference" => %{"message_id" => "600"}}] = posts("700")
    refute reload(ctx).late_announcement_pending?
  end

  test "refused everywhere, it stays pending for the next change", ctx do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, _, _ -> {403, %{"code" => 50_001}}
      :patch, _, _ -> {200, %{}}
    end)

    move(ctx, 8)
    capture_log(fn -> sync(ctx) end)
    assert reload(ctx).late_announcement_pending?

    discord_works()
    edit(ctx, %{title: "Renamed"})
    sync(ctx)
    assert [_ | _] = thread_posts()
  end

  test "many people are split over messages that fit", ctx do
    session = %{
      reload(ctx)
      | title: String.duplicate("🎲", 100),
        starts_at: DateTime.add(ctx.session.starts_at, 60)
    }

    ids = Enum.map(1..150, &(1_000_000_000_000_000_000 + &1))
    venue = %{name: String.duplicate("v", 3000)}

    messages =
      Announcement.messages(%{session | venue: venue, announced_venue_id: nil}, nil, ids)

    assert Enum.flat_map(messages, & &1.allowed_mentions.users) == Enum.map(ids, &to_string/1)

    for message <- messages do
      assert length(message.allowed_mentions.users) <= 100
      units = byte_size(:unicode.characters_to_binary(message.content, :utf8, :utf16))
      assert div(units, 2) <= 2000
    end
  end
end

defmodule TableTime.Discord.RecoveryTest do
  @moduledoc "What happens after Discord refused something, or people removed it."
  use TableTime.DataCase, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    host = member_fixture(guild)
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    session =
      session_fixture(guild, host, %{
        starts_at_local: NaiveDateTime.add(now, 6, :hour),
        ends_at_local: NaiveDateTime.add(now, 9, :hour)
      })

    going = member_fixture(guild)
    Scheduling.join_session!(session.id, actor: going, tenant: guild)

    ctx = %{guild: guild, host: host, session: session, going: going}
    stub_rest(&works/3)
    sync(ctx)
    flush()
    ctx
  end

  defp works(:post, ["guilds" | _], _), do: {200, %{"id" => "500"}}
  defp works(:post, ["channels", "701" | _], _), do: {200, %{"id" => "601"}}
  defp works(:post, ["channels" | _], _), do: {200, %{"id" => "600"}}
  defp works(:patch, _, _), do: {200, %{}}
  defp works(:get, ["guilds" | _], _), do: {200, %{}}

  defp no_access_to_700(_method, ["channels", "700" | _], _),
    do: {403, %{"code" => 50_001, "message" => "Missing Access"}}

  defp no_access_to_700(method, path, params), do: works(method, path, params)

  defp sync(ctx), do: assert(:ok = SessionSync.run(ctx.session.id, ctx.guild.id))

  defp reload(ctx) do
    Scheduling.get_session!(ctx.session.id,
      tenant: ctx.guild,
      authorize?: false,
      load: [:needs_discord_sync?]
    )
  end

  defp set_up(ctx, channel_id) do
    Scheduling.setup_guild!(
      ctx.guild,
      %{booking_channel_id: channel_id, default_timezone: "Etc/UTC"},
      authorize?: false
    )
  end

  defp cancel(ctx),
    do: Scheduling.cancel_session!(reload(ctx), tenant: ctx.guild, authorize?: false)

  defp pings(ctx, channel) do
    mention = "<@#{ctx.going.discord_id}>"

    for {:discord, :post, ["channels", ^channel, "messages"], %{"content" => content}} <- flush(),
        content =~ mention,
        do: content
  end

  defp flush do
    receive do
      {:discord, _, _, _} = call -> [call | flush()]
      _ -> flush()
    after
      0 -> []
    end
  end

  test "setup with a new channel reposts sessions from one the bot lost", ctx do
    stub_rest(&no_access_to_700/3)
    set_up(ctx, 701)
    capture_log(fn -> sync(ctx) end)

    assert %{discord_channel_id: 701, discord_message_id: 601, needs_discord_sync?: false} =
             reload(ctx)
  end

  test "a late cancellation reaches people in the new channel", ctx do
    stub_rest(&no_access_to_700/3)
    set_up(ctx, 701)
    cancel(ctx)
    capture_log(fn -> sync(ctx) end)

    assert [content] = pings(ctx, "701")
    assert content =~ "cancelled"
    refute reload(ctx).late_announcement_pending?
  end

  test "a late change reaches people in the new channel when the old one is read-only", ctx do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["channels", "700" | _], _ -> {403, %{"code" => 50_013}}
      method, path, params -> works(method, path, params)
    end)

    set_up(ctx, 701)
    cancel(ctx)
    capture_log(fn -> sync(ctx) end)

    assert [_] = pings(ctx, "701")
    refute reload(ctx).late_announcement_pending?
  end

  test "a late cancellation is announced though the message was deleted", ctx do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, ["channels" | _], _ -> {404, %{"code" => 10_008}}
      method, path, params -> works(method, path, params)
    end)

    cancel(ctx)
    sync(ctx)

    assert [content] = pings(ctx, "700")
    assert content =~ "cancelled"
    refute reload(ctx).late_announcement_pending?
  end

  test "setup again makes up for a cancellation that was refused", ctx do
    stub_rest(&no_access_to_700/3)
    cancel(ctx)
    capture_log(fn -> sync(ctx) end)
    assert reload(ctx).late_announcement_pending?
    flush()

    stub_rest(&works/3)
    set_up(ctx, 700)
    sync(ctx)

    assert_received {:discord, :patch, ["channels", "700" | _], %{"components" => []}}
    refute reload(ctx).late_announcement_pending?
  end

  test "nobody is told about a session that's over", ctx do
    cancel(ctx)
    past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
    Ash.Seed.update!(reload(ctx), %{ends_at: past})
    sync(ctx)

    assert pings(ctx, "600") == []
    refute reload(ctx).late_announcement_pending?
  end
end
